//
//  StreamBoundsNode.swift
//  Fabric
//

import Foundation
import Metal
import Satin
import simd

/// The axis-aligned bounds of a Vector3 stream on the GPU, each a one-element stream.
public final class StreamBoundsNode: Node
{
    override public class var name: String { "Stream Bounds" }
    override public class var nodeType: Node.NodeType { .Streams }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String { "The axis-aligned box around a Vector3 stream's elements on the GPU: its Minimum and Maximum corners, Center and Size, each a one-element stream. An empty stream has no bounds, and each output is an empty stream." }

    override public class func registerPorts(context: Context) -> [(name: String, port: Port)]
    {
        super.registerPorts(context: context) + [
            ("inputPositions", NodePort<GPUStream<simd_float3>>(name: "Positions", kind: .Inlet, description: "The positions to bound")),
            ("outputMinimum", NodePort<GPUStream<simd_float3>>(name: "Minimum", kind: .Outlet, description: "The box's lowest corner, the least of each component")),
            ("outputMaximum", NodePort<GPUStream<simd_float3>>(name: "Maximum", kind: .Outlet, description: "The box's highest corner, the greatest of each component")),
            ("outputCenter", NodePort<GPUStream<simd_float3>>(name: "Center", kind: .Outlet, description: "Midway between Minimum and Maximum")),
            ("outputSize", NodePort<GPUStream<simd_float3>>(name: "Size", kind: .Outlet, description: "Maximum less Minimum, the box's extent along each axis")),
        ]
    }

    public var inputPositions: NodePort<GPUStream<simd_float3>> { port(named: "inputPositions") }
    public var outputMinimum: NodePort<GPUStream<simd_float3>> { port(named: "outputMinimum") }
    public var outputMaximum: NodePort<GPUStream<simd_float3>> { port(named: "outputMaximum") }
    public var outputCenter: NodePort<GPUStream<simd_float3>> { port(named: "outputCenter") }
    public var outputSize: NodePort<GPUStream<simd_float3>> { port(named: "outputSize") }

    private static let functionNames = [StreamReduction.boundsStreamFunctionName, StreamReduction.boundsPartialsFunctionName, "streamBoundsFinish"]

    private let kernel = ComputeKernel()
    private var kernelChanged = true
    private lazy var placeholder: MTLBuffer? = context.device.makeBuffer(length: 16, options: .storageModeShared)
    private var emptyAttribute: PublishedAttribute?
    private var layoutScratch = ContiguousArray<StreamKernel.Layout>()

    override public func enableExecution(renderer: GraphRenderer) throws
    {
        kernel.compile(source: Self.kernelSource, functionNames: Self.functionNames, device: context.device)
        kernelChanged = true
        invalidatePresentation()
        try super.enableExecution(renderer: renderer)
    }

    override public func disableExecution(renderer: GraphRenderer) throws
    {
        kernel.release()
        try super.disableExecution(renderer: renderer)
    }

    override public func deriveStatuses() -> [NodeStatus] { kernel.failure.map { [NodeStatus.error($0)] } ?? [] }

    static var kernelSource: String
    {
        let fields = [StreamKernelField(name: "a", elementType: .Vector3)]
        return StreamReduction.source(elementType: .Vector3, kernels: """
        // The four outputs and their count, none for an empty stream.
        kernel void streamBoundsFinish(device FabricReduceValue *minimum [[buffer(1)]],
        \(StreamKernel.inputParameters(fields, firstBuffer: 2))
            device const FabricReduceValue *minimumTotal [[buffer(10)]],
            device uint *arguments [[buffer(12)]],
            device FabricReduceValue *maximum [[buffer(13)]],
            device const FabricReduceValue *maximumTotal [[buffer(14)]],
            device FabricReduceValue *center [[buffer(15)]],
            device FabricReduceValue *size [[buffer(16)]],
            uint id [[thread_position_in_grid]]) {
        \(StreamKernel.inputsInitializer(structName: "StreamReductionInputs", fields: fields))
            if (id != 0) { return; }
            const uint live = inputs.a.count();
            const float4 low = live > 0 ? minimumTotal[0] : float4(0.0);
            const float4 high = live > 0 ? maximumTotal[0] : float4(0.0);
            minimum[0] = low;
            maximum[0] = high;
            center[0] = (low + high) * 0.5;
            size[0] = high - low;
            fabricWriteCount(arguments, live > 0 ? 1u : 0u);
        }
        """)
    }

    override public func execute(renderer: GraphRenderer,
                                 executionInfo: GraphExecutionInfo,
                                 renderPassDescriptor: MTLRenderPassDescriptor,
                                 commandBuffer: MTLCommandBuffer) throws
    {
        let kernelJustChanged = kernelChanged
        kernelChanged = false
        guard kernelJustChanged || inputPositions.valueDidChange else { return }
        let outputs: [any GPUStreamPort] = [outputMinimum, outputMaximum, outputCenter, outputSize]

        guard let stream = inputPositions.currentStream, let pipelines = kernel.pipelines,
              pipelines.count == Self.functionNames.count, let placeholder
        else
        {
            for output in outputs { output.clearStream() }
            return
        }

        let storage = StreamKernel.outputStorage(.Vector3)
        let layout = AttributeLayout(scalar: storage.scalar, components: storage.components, byteOffset: 0, byteStride: storage.byteStride)

        if case .known(0) = stream.count
        {
            if emptyAttribute == nil { emptyAttribute = PublishedAttribute(adopting: placeholder, layout: layout, count: 0) }
            if let emptyAttribute { for output in outputs { try output.sendStream(attribute: emptyAttribute, count: .known(0)) } }
            return
        }

        let allocator = context.gpuAllocator
        let capacity = stream.count.capacity
        let minimumLevels = try StreamReduction.makeLevels(capacity: capacity, elementType: .Vector3, allocator: allocator, label: "Stream Bounds Minimum Partials")
        let maximumLevels = try StreamReduction.makeLevels(capacity: capacity, elementType: .Vector3, allocator: allocator, label: "Stream Bounds Maximum Partials")
        let results = try ["Minimum", "Maximum", "Center", "Size"].map { name in
            try allocator.makeBuffer(length: storage.byteStride, memoryClass: .gpuOnly, label: "Stream Bounds " + name)
        }
        let countBuffer = try StreamList.makeCountBuffer(allocator: allocator, label: "Stream Bounds Count")

        guard let encoder = commandBuffer.makeComputeCommandEncoder(), let minimumTotal = minimumLevels.last, let maximumTotal = maximumLevels.last else
        {
            throw FabricError(.execution(.gpu), severity: .recoverable, message: "Unable to encode Stream Bounds")
        }
        encoder.label = "Stream Bounds"
        StreamKernel.bind(streams: [stream], encoder: encoder, firstBuffer: 2, placeholder: placeholder, layouts: &layoutScratch)
        StreamReduction.encodeBounds(capacity: capacity, minimumLevels: minimumLevels, maximumLevels: maximumLevels, encoder: encoder,
                                     stream: pipelines[0], partials: pipelines[1])

        encoder.setComputePipelineState(pipelines[2])
        encoder.setBuffer(results[0], offset: 0, index: 1)
        encoder.setBuffer(minimumTotal, offset: 0, index: 10)
        encoder.setBuffer(countBuffer, offset: 0, index: 12)
        encoder.setBuffer(results[1], offset: 0, index: 13)
        encoder.setBuffer(maximumTotal, offset: 0, index: 14)
        encoder.setBuffer(results[2], offset: 0, index: 15)
        encoder.setBuffer(results[3], offset: 0, index: 16)
        encoder.dispatchThreads(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
        encoder.endEncoding()

        let count: GPUStreamCount
        switch stream.count
        {
        case .known: count = .known(1)
        case .gpu: count = .gpu(try PointsDrawArguments(buffer: countBuffer, offset: 0), capacity: 1)
        }
        for (output, buffer) in zip(outputs, results)
        {
            try output.sendStream(attribute: PublishedAttribute(adopting: buffer, layout: layout, count: 1), count: count)
        }
    }
}
