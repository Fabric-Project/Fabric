//
//  StreamInterleaveNode.swift
//  Fabric
//

import Foundation
import Metal
import Satin
import simd

/// Interleaves two streams on the GPU: A's first element, B's first, A's second, B's second, and so
/// on, twice their count. Line starts and ends become one list Geometry Compose draws as lines.
/// Reads each input using its own layout and writes canonical storage for the element type.
public final class StreamInterleaveNode: StrategyNode
{
    override public class var name: String { "Stream Interleave" }
    override public class var nodeType: Node.NodeType { .Streams }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String { "Makes one stream on the GPU from two, taking their elements in turn: A's first, B's first, A's second, B's second, and so on, twice their count, a count the GPU wrote included. The longer of A and B sets the count: the shorter repeats its last element, so a one-element one pairs with every element of the other. Line starts and ends become pairs Geometry Compose draws with the Line primitive. Choose the element type in Settings." }

    /// A and B, by their position among the counts combined.
    private static let inputNames = ["A", "B"]

    override public class var strategyOptions: [any NodeStrategyOption] { PortType.streamElementTypes }

    public var elementType: PortType { strategyOption(as: PortType.self) ?? .Vector3 }

    private let kernel = ComputeKernel()
    private var kernelChanged = true
    private var executionStatus: NodeStatus?
    // Resolved when the element type changes, so execution looks up nothing.
    private var resolvedA: (any GPUStreamPort)?
    private var resolvedB: (any GPUStreamPort)?
    private var resolvedOutput: (any GPUStreamPort)?

    private var layoutScratch = ContiguousArray<StreamKernel.Layout>()

    private struct InterleaveUniforms
    {
        var capacity: UInt32
    }

    private func compileKernel()
    {
        kernel.compile(source: Self.source(elementType: elementType), functionNames: ["streamInterleave", "streamInterleaveCount"], device: context.device)
        kernelChanged = true
        invalidatePresentation()
    }

    override public func rebuildPorts(forStrategy strategy: (any NodeStrategyOption)?)
    {
        super.rebuildPorts(forStrategy: strategy)
        guard let elementType = strategy as? PortType else { return }

        let streamType = PortType.Stream(elementType: elementType)
        addOrReplaceDynamicPortPreservingIdentity(name: "inputA", displayName: "A", portType: streamType,
                                                  kind: .Inlet, description: "Taken first in each pair, such as line starts")
        addOrReplaceDynamicPortPreservingIdentity(name: "inputB", displayName: "B", portType: streamType,
                                                  kind: .Inlet, description: "Taken second in each pair, such as line ends")
        addOrReplaceDynamicPortPreservingIdentity(name: "outputStream", displayName: "Interleaved", portType: streamType,
                                                  kind: .Outlet, description: "A and B's elements in turn, twice their count")
        let portOrder = ["inputA", "inputB", "outputStream"]
        let reordered: [Port] = portOrder.compactMap { name in let port: Port? = findPort(named: name); return port }
        if reordered.count == ports.count { reorderPorts(reordered) }

        let a: Port? = findPort(named: "inputA")
        let b: Port? = findPort(named: "inputB")
        let output: Port? = findPort(named: "outputStream")
        resolvedA = a as? any GPUStreamPort
        resolvedB = b as? any GPUStreamPort
        resolvedOutput = output as? any GPUStreamPort
        kernelChanged = true
        if executionState != .disabled { compileKernel() }
    }

    override public func enableExecution(renderer: GraphRenderer) throws
    {
        compileKernel()
        try super.enableExecution(renderer: renderer)
    }

    override public func disableExecution(renderer: GraphRenderer) throws
    {
        kernel.release()
        try super.disableExecution(renderer: renderer)
    }

    override public func deriveStatuses() -> [NodeStatus]
    {
        [kernel.failure.map { NodeStatus.error($0) }, executionStatus].compactMap { $0 }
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
        let kernelJustChanged = kernelChanged
        kernelChanged = false
        let inputsChanged = ports.contains { $0.kind == .Inlet && $0.valueDidChange }
        guard kernelJustChanged || inputsChanged, let output = resolvedOutput else { return }

        guard let a = resolvedA?.currentStream, let b = resolvedB?.currentStream else
        {
            // Nothing wired is a node at rest; one of the two missing is a warning.
            let isWired = resolvedA?.currentStream != nil || resolvedB?.currentStream != nil
            setExecutionStatus(isWired ? .warning("Connect both A and B to interleave") : nil)
            output.clearStream()
            return
        }
        // Read together by the one count rule: the longer sets the count, the shorter repeats its last element.
        let combined = GPUStreamCount.combined([a.count, b.count])
        setExecutionStatus(combined?.difference.map {
            .warning($0.warning(shorterName: Self.inputNames[$0.shorter], longerName: Self.inputNames[$0.longer]))
        })
        guard let pipelines = kernel.pipelines, pipelines.count == 2 else
        {
            output.clearStream()
            return
        }

        let storage = StreamKernel.outputStorage(elementType)
        let outputStride = storage.byteStride
        let capacity = (combined?.capacity ?? 0) * 2
        let allocator = context.gpuAllocator
        let buffer = try allocator.makeBuffer(length: max(capacity, 1) * outputStride, memoryClass: .gpuOnly, label: "Stream Interleave")

        var count = GPUStreamCount.known(capacity)
        if capacity > 0
        {
            // A count the GPU wrote, the inputs' shared one or one only the GPU can decide, is doubled there.
            var countIsOnGPU = combined?.count == nil
            if case .gpu? = combined?.count { countIsOnGPU = true }
            var doubled: PointsDrawArguments?
            if countIsOnGPU
            {
                let record = try allocator.makeBuffer(length: PointsDrawArguments.recordLength, memoryClass: .gpuOnly,
                                                      label: "Stream Interleave Count")
                doubled = try PointsDrawArguments(buffer: record, offset: 0)
            }
            var uniforms = InterleaveUniforms(capacity: UInt32(capacity))
            guard let encoder = commandBuffer.makeComputeCommandEncoder() else
            {
                throw FabricError(.execution(.gpu), severity: .recoverable, message: "Unable to encode Stream Interleave")
            }
            encoder.label = "Stream Interleave"
            encoder.setComputePipelineState(pipelines[0])
            encoder.setBuffer(buffer, offset: 0, index: 0)
            encoder.setBytes(&uniforms, length: MemoryLayout<InterleaveUniforms>.stride, index: 1)
            StreamKernel.bind(streams: [a, b], encoder: encoder, firstBuffer: 2,
                              placeholder: a.attribute.buffer, layouts: &layoutScratch)
            BaseGPUPointsNode.dispatchPerPoint(encoder, pipeline: pipelines[0], count: capacity)
            if let doubled
            {
                // The inputs' count by FabricCountRule, doubled, as the whole draw record a count is.
                encoder.setComputePipelineState(pipelines[1])
                encoder.setBuffer(doubled.buffer, offset: doubled.offset, index: 7)
                encoder.dispatchThreads(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
                count = .gpu(doubled, capacity: capacity)
            }
            encoder.endEncoding()
        }
        try output.sendStream(attribute: PublishedAttribute(adopting: buffer,
                                                            layout: AttributeLayout(scalar: storage.scalar, components: storage.components,
                                                                                    byteOffset: 0, byteStride: outputStride),
                                                            count: capacity),
                              count: count)
    }

    static func source(elementType: PortType) -> String
    {
        let fields = [StreamKernelField(name: "a", elementType: elementType), StreamKernelField(name: "b", elementType: elementType)]
        let storage = StreamKernel.outputStorage(elementType)
        return """
        #include <metal_stdlib>
        using namespace metal;

        \(StreamKernel.preamble)
        \(StreamList.writeCountHelper)
        \(StreamKernel.inputsStruct(named: "InterleaveInputs", fields: fields))

        struct InterleaveUniforms { uint capacity; };

        kernel void streamInterleave(device \(storage.bufferType) *output [[buffer(0)]],
                                     constant InterleaveUniforms &uniforms [[buffer(1)]],
        \(StreamKernel.inputParameters(fields, firstBuffer: 2))
                                     uint id [[thread_position_in_grid]]) {
            if (id >= uniforms.capacity) { return; }
        \(StreamKernel.inputsInitializer(structName: "InterleaveInputs", fields: fields))
            \(StreamKernel.metalType(elementType)) value;
            // A shorter input repeats its last element, so a one-element one applies to every pair.
            if ((id & 1u) == 0) { value = fabricRepeatLast(inputs.a, id / 2); }
            else { value = fabricRepeatLast(inputs.b, id / 2); }
            output[id] = \(storage.store("value"));
        }

        // The inputs' count by FabricCountRule, bounded by capacity and doubled for the output.
        kernel void streamInterleaveCount(constant InterleaveUniforms &uniforms [[buffer(1)]],
        \(StreamKernel.inputParameters(fields, firstBuffer: 2))
                                          device uint *doubled [[buffer(7)]],
                                          uint id [[thread_position_in_grid]]) {
            if (id != 0) { return; }
        \(StreamKernel.inputsInitializer(structName: "InterleaveInputs", fields: fields))
            FabricCountRule rule;
            rule.add(inputs.a.stream);
            rule.add(inputs.b.stream);
            fabricWriteCount(doubled, min(rule.result(), uniforms.capacity / 2) * 2);
        }
        """
    }
}
