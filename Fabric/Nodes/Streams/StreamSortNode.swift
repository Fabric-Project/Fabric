//
//  StreamSortNode.swift
//  Fabric
//

import Foundation
import Metal
import Satin
import simd

/// Orders a stream's elements by Float keys on the GPU and outputs the order as an Index Stream:
/// the indices of the keys from smallest to largest, or largest to smallest. Gather a stream by it
/// to sort that stream, or give it to Geometry Compose as Connectivity to draw points in that order.
public final class StreamSortNode: Node
{
    override public class var name: String { "Stream Sort" }
    override public class var nodeType: Node.NodeType { .Streams }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String { "Orders elements by Keys on the GPU and outputs their indices in that order, smallest key first, or largest with Descending: an Index Stream with the keys' count. Equal keys keep their order. Gather a stream by it to sort that stream, or wire it into Geometry Compose's Connectivity to draw in that order. A count the GPU wrote sorts only the counted keys, which come first. Random keys shuffle." }

    override public class func registerPorts(context: Context) -> [(name: String, port: Port)]
    {
        super.registerPorts(context: context) + [
            ("inputKeys", NodePort<GPUStream<Float>>(name: "Keys", kind: .Inlet, description: "One key per element")),
            ("inputDescending", ParameterPort(parameter: BoolParameter("Descending", false, .button, "Orders the largest key first"))),
            ("outputIndices", NodePort<GPUStream<Int>>(name: "Indices", kind: .Outlet, description: "The elements' indices in key order")),
        ]
    }

    public var inputKeys: NodePort<GPUStream<Float>> { port(named: "inputKeys") }
    public var inputDescending: ParameterPort<Bool> { port(named: "inputDescending") }
    public var outputIndices: NodePort<GPUStream<Int>> { port(named: "outputIndices") }

    private let keyKernel = ComputeKernel()
    private var sorter: GPURadixSort?
    private var sorterFailure: String?
    private var executionStatus: NodeStatus?
    /// Set when the kernels compile, so the next execution sorts even with unchanged inputs.
    private var kernelsChanged = true

    private struct SortKeyUniforms
    {
        var capacity: UInt32
        var stride: UInt32
        var offset: UInt32
        var scalar: UInt32
        var hasGPUCount: UInt32
        var descending: UInt32
        var reserved0: UInt32 = 0
        var reserved1: UInt32 = 0
    }

    /// Compiles the key kernel and the sort here, never in `execute`.
    override public func enableExecution(renderer: GraphRenderer) throws
    {
        keyKernel.compile(source: Self.keySource, functionNames: ["sortStreamKeys"], device: context.device)
        do
        {
            sorter = try GPURadixSort(device: context.device)
            sorterFailure = nil
        }
        catch
        {
            sorter = nil
            sorterFailure = "\(error)"
        }
        kernelsChanged = true
        invalidatePresentation()
        try super.enableExecution(renderer: renderer)
    }

    override public func disableExecution(renderer: GraphRenderer) throws
    {
        keyKernel.release()
        sorter = nil
        try super.disableExecution(renderer: renderer)
    }

    override public func deriveStatuses() -> [NodeStatus]
    {
        [keyKernel.failure.map { NodeStatus.error($0) }, sorterFailure.map { NodeStatus.error($0) }, executionStatus].compactMap { $0 }
    }

    private func setExecutionStatus(_ status: NodeStatus?)
    {
        guard status != executionStatus else { return }
        executionStatus = status
        invalidatePresentation()
    }

    override public func execute(renderer: GraphRenderer,
                                 executionInfo: GraphExecutionInfo,
                                 renderPassDescriptor: MTLRenderPassDescriptor,
                                 commandBuffer: MTLCommandBuffer) throws
    {
        let kernelsJustChanged = kernelsChanged
        kernelsChanged = false
        guard kernelsJustChanged || inputKeys.valueDidChange || inputDescending.valueDidChange else { return }

        guard let keys = inputKeys.value else
        {
            setExecutionStatus(nil)
            outputIndices.send(nil)
            return
        }
        guard let pipeline = keyKernel.pipelines?.first, let sorter else
        {
            outputIndices.send(nil)
            return
        }
        let capacity = keys.count.capacity
        guard capacity <= GPURadixSort.maxCount else
        {
            setExecutionStatus(.error("Stream Sort sorts at most \(GPURadixSort.maxCount) keys"))
            outputIndices.send(nil)
            return
        }
        setExecutionStatus(nil)

        let allocator = context.gpuAllocator
        let indexLayout = AttributeLayout(scalar: .int32, components: 1, byteOffset: 0, byteStride: 4)
        let indices = try allocator.makeBuffer(length: max(capacity, 1) * 4, memoryClass: .gpuOnly, label: "Stream Sort Indices")
        if capacity > 0
        {
            let sortKeys = try allocator.makeBuffer(length: capacity * 4, memoryClass: .gpuOnly, label: "Stream Sort Keys")
            let layout = keys.attribute.layout
            var uniforms = SortKeyUniforms(capacity: UInt32(capacity), stride: UInt32(layout.byteStride), offset: UInt32(layout.byteOffset),
                                           scalar: layout.scalar == .float16 ? 1 : 0, hasGPUCount: 0, descending: inputDescending.value == true ? 1 : 0)
            var liveCount: PointsDrawArguments?
            if case let .gpu(arguments, _) = keys.count
            {
                liveCount = arguments
                uniforms.hasGPUCount = 1
            }
            guard let encoder = commandBuffer.makeComputeCommandEncoder() else
            {
                throw FabricError(.execution(.gpu), severity: .recoverable, message: "Unable to encode Stream Sort")
            }
            encoder.label = "Stream Sort Keys"
            encoder.setComputePipelineState(pipeline)
            encoder.setBuffer(keys.attribute.buffer, offset: 0, index: 0)
            encoder.setBuffer(sortKeys, offset: 0, index: 1)
            encoder.setBytes(&uniforms, length: MemoryLayout<SortKeyUniforms>.stride, index: 2)
            // Without a GPU count, the keys stand in; the kernel never reads them as one.
            encoder.setBuffer(liveCount?.buffer ?? keys.attribute.buffer, offset: liveCount?.offset ?? 0, index: 3)
            BaseGPUPointsNode.dispatchPerPoint(encoder, pipeline: pipeline, count: capacity)
            encoder.endEncoding()

            try sorter.encode(commandBuffer: commandBuffer, keys: sortKeys, count: capacity, output: indices)
        }
        outputIndices.send(try GPUStream(attribute: PublishedAttribute(adopting: indices, layout: indexLayout, count: capacity), count: keys.count))
    }

    /// One sortable UInt32 per key: floats order like these, smallest first, or largest with
    /// `descending`. Keys past a GPU-written count get the largest, so, the sort being stable, every
    /// counted key's index comes before them.
    static let keySource = """
    #include <metal_stdlib>
    using namespace metal;

    struct SortKeyUniforms {
        uint capacity;
        uint stride;
        uint offset;
        uint scalar;      // 0 float32, 1 float16
        uint hasGPUCount;
        uint descending;
        uint reserved0;
        uint reserved1;
    };

    kernel void sortStreamKeys(device const uchar *data [[buffer(0)]],
                               device uint *keys [[buffer(1)]],
                               constant SortKeyUniforms &u [[buffer(2)]],
                               device const uint *gpuCount [[buffer(3)]],
                               uint id [[thread_position_in_grid]]) {
        if (id >= u.capacity) { return; }
        const uint live = u.hasGPUCount != 0 ? min(gpuCount[0], u.capacity) : u.capacity;
        if (id >= live) { keys[id] = 0xFFFFFFFFu; return; }
        device const uchar *element = data + u.offset + id * u.stride;
        const float value = u.scalar == 1 ? float(*(device const half *)element) : *(device const float *)element;
        // Negative floats order backwards as bits, so flip them; positive ones get the top bit.
        const uint bits = as_type<uint>(value);
        const uint ascending = (bits & 0x80000000u) != 0 ? ~bits : (bits | 0x80000000u);
        keys[id] = u.descending != 0 ? ~ascending : ascending;
    }
    """
}
