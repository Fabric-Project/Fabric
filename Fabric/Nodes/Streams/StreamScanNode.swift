//
//  StreamScanNode.swift
//  Fabric
//

import Foundation
import Metal
import Satin
import simd

/// Which running sum Stream Scan gives.
public enum StreamScanMode: String, CaseIterable
{
    case inclusive = "Inclusive"
    case exclusive = "Exclusive"
}

/// Running sums of a stream on the GPU: each element of Result is the sum of Stream's elements up
/// to it, with it (Inclusive) or before it (Exclusive).
public final class StreamScanNode: StrategyNode
{
    override public class var name: String { "Stream Scan" }
    override public class var nodeType: Node.NodeType { .Streams }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String { "Running sums of Stream on the GPU, component by component, one element per element. Inclusive sums each element and those before it; Exclusive only those before it, starting at zero, so it gives each element's offset. Choose the element type in Settings." }

    override public class var strategyOptions: [any NodeStrategyOption] { [PortType.Float, PortType.Int, PortType.Vector2, PortType.Vector3, PortType.Vector4] }

    override public class func registerPorts(context: Context) -> [(name: String, port: Port)]
    {
        super.registerPorts(context: context) + [
            ("inputMode", ParameterPort(parameter: StringParameter("Mode", StreamScanMode.inclusive.rawValue,
                                                                   StreamScanMode.allCases.map(\.rawValue), .dropdown,
                                                                   "Inclusive sums each element with those before it; Exclusive only those before it"))),
        ]
    }

    public var inputMode: ParameterPort<String> { port(named: "inputMode") }

    public var mode: StreamScanMode
    {
        get { StreamScanMode(rawValue: inputMode.value ?? "") ?? .inclusive }
        set { inputMode.value = newValue.rawValue }
    }

    public var elementType: PortType { strategyOption(as: PortType.self) ?? .Float }

    private static let functionNames = ["streamScanLoad", "streamScanBlocks", "streamScanAddOffsets", "streamScanShift"]

    private let kernel = ComputeKernel()
    private var kernelChanged = true
    private lazy var placeholder: MTLBuffer? = context.device.makeBuffer(length: 16, options: .storageModeShared)
    private var emptyAttribute: PublishedAttribute?
    private var layoutScratch = ContiguousArray<StreamKernel.Layout>()

    private var resolvedInput: (any GPUStreamPort)?
    private var resolvedOutput: (any GPUStreamPort)?

    override public func rebuildPorts(forStrategy strategy: (any NodeStrategyOption)?)
    {
        super.rebuildPorts(forStrategy: strategy)
        guard let elementType = strategy as? PortType else { return }

        addOrReplaceDynamicPortPreservingIdentity(name: "inputStream", displayName: "Stream", portType: .Stream(elementType: elementType),
                                                  kind: .Inlet, description: "The stream to sum")
        addOrReplaceDynamicPortPreservingIdentity(name: "outputStream", displayName: "Result", portType: .Stream(elementType: elementType),
                                                  kind: .Outlet, description: "The running sum at each element")

        let portOrder = ["inputStream", "inputMode", "outputStream"]
        let reordered: [Port] = portOrder.compactMap { name in let port: Port? = findPort(named: name); return port }
        if reordered.count == self.ports.count { reorderPorts(reordered) }

        let input: Port? = findPort(named: "inputStream")
        resolvedInput = input as? any GPUStreamPort
        let output: Port? = findPort(named: "outputStream")
        resolvedOutput = output as? any GPUStreamPort

        if executionState != .disabled { compileKernel() }
    }

    // MARK: Kernel

    private func compileKernel()
    {
        kernel.compile(source: Self.kernelSource(for: elementType), functionNames: Self.functionNames, device: context.device)
        kernelChanged = true
        invalidatePresentation()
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

    override public func deriveStatuses() -> [NodeStatus] { kernel.failure.map { [NodeStatus.error($0)] } ?? [] }

    /// Copies the stream into the scan's storage, zero past its count; scans in place; and, for
    /// Exclusive, shifts it one element on into the result.
    static func kernelSource(for elementType: PortType) -> String
    {
        let storage = StreamKernel.outputStorage(elementType)
        let type = storage.bufferType
        let fields = [StreamKernelField(name: "a", elementType: elementType)]
        return """
        #include <metal_stdlib>
        using namespace metal;

        \(StreamKernel.preamble)

        \(StreamKernel.inputsStruct(named: "StreamScanInputs", fields: fields))

        kernel void streamScanLoad(constant uint &capacity [[buffer(0)]],
            device \(type) *data [[buffer(1)]],
        \(StreamKernel.inputParameters(fields, firstBuffer: 2))
            uint id [[thread_position_in_grid]]) {
        \(StreamKernel.inputsInitializer(structName: "StreamScanInputs", fields: fields))
            if (id >= capacity) { return; }
            data[id] = \(storage.store("inputs.a.read(id)"));
        }

        kernel void streamScanShift(constant uint &capacity [[buffer(0)]],
            device const \(type) *data [[buffer(1)]],
            device \(type) *result [[buffer(10)]],
            uint id [[thread_position_in_grid]]) {
            if (id >= capacity) { return; }
            result[id] = id > 0 ? data[id - 1] : \(type)(0);
        }

        \(StreamScan.source(type: type, scanName: "streamScanBlocks", addOffsetsName: "streamScanAddOffsets"))
        """
    }

    // MARK: Execute

    override public func execute(renderer: GraphRenderer,
                                 executionInfo: GraphExecutionInfo,
                                 renderPassDescriptor: MTLRenderPassDescriptor,
                                 commandBuffer: MTLCommandBuffer) throws
    {
        let kernelJustChanged = kernelChanged
        kernelChanged = false
        let inputsChanged = ports.contains { $0.kind == .Inlet && $0.valueDidChange }
        guard kernelJustChanged || inputsChanged, let output = resolvedOutput else { return }

        guard let stream = resolvedInput?.currentStream, let pipelines = kernel.pipelines,
              pipelines.count == Self.functionNames.count, let placeholder
        else
        {
            output.clearStream()
            return
        }

        let storage = StreamKernel.outputStorage(elementType)
        let layout = AttributeLayout(scalar: storage.scalar, components: storage.components, byteOffset: 0, byteStride: storage.byteStride)
        let capacity = stream.count.capacity
        guard capacity > 0 else
        {
            if emptyAttribute?.layout != layout { emptyAttribute = PublishedAttribute(adopting: placeholder, layout: layout, count: 0) }
            if let emptyAttribute { try output.sendStream(attribute: emptyAttribute, count: stream.count) }
            return
        }

        let exclusive = mode == .exclusive
        let allocator = context.gpuAllocator
        let data = try allocator.makeBuffer(length: capacity * storage.byteStride, memoryClass: .gpuOnly, label: "Stream Scan")
        var shifted: MTLBuffer?
        if exclusive
        {
            shifted = try allocator.makeBuffer(length: capacity * storage.byteStride, memoryClass: .gpuOnly, label: "Stream Scan Exclusive")
        }
        let scratch = try StreamScan.makeScratch(count: capacity, stride: storage.byteStride, allocator: allocator, label: "Stream Scan Blocks")

        guard let encoder = commandBuffer.makeComputeCommandEncoder() else
        {
            throw FabricError(.execution(.gpu), severity: .recoverable, message: "Unable to encode Stream Scan")
        }
        encoder.label = "Stream Scan"
        var capacityValue = UInt32(capacity)

        encoder.setComputePipelineState(pipelines[0])
        encoder.setBytes(&capacityValue, length: 4, index: 0)
        encoder.setBuffer(data, offset: 0, index: 1)
        StreamKernel.bind(streams: [stream], encoder: encoder, firstBuffer: 2, placeholder: placeholder, layouts: &layoutScratch)
        BaseGPUPointsNode.dispatchPerPoint(encoder, pipeline: pipelines[0], count: capacity)

        StreamScan.encodeInclusive(data, count: capacity, scratch: scratch[...], encoder: encoder, scan: pipelines[1], addOffsets: pipelines[2])

        if let shifted
        {
            encoder.setComputePipelineState(pipelines[3])
            encoder.setBytes(&capacityValue, length: 4, index: 0)
            encoder.setBuffer(data, offset: 0, index: 1)
            encoder.setBuffer(shifted, offset: 0, index: 10)
            BaseGPUPointsNode.dispatchPerPoint(encoder, pipeline: pipelines[3], count: capacity)
        }
        encoder.endEncoding()

        try output.sendStream(attribute: PublishedAttribute(adopting: shifted ?? data, layout: layout, count: capacity), count: stream.count)
    }
}
