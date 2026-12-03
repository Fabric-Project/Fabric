//
//  StreamReduceNode.swift
//  Fabric
//

import Foundation
import Metal
import Satin
import simd

/// What Stream Reduce makes of a stream.
public enum StreamReduceOperation: String, CaseIterable
{
    case sum = "Sum"
    case minimum = "Minimum"
    case maximum = "Maximum"
    case average = "Average"

    /// The reduction that runs: Average sums, then divides.
    var reduction: StreamReduction.Operation
    {
        switch self
        {
        case .sum, .average: return .sum
        case .minimum: return .minimum
        case .maximum: return .maximum
        }
    }

    var kernelIndex: UInt32 { UInt32(Self.allCases.firstIndex(of: self) ?? 0) }
}

/// Reduces a stream to a one-element stream on the GPU: its sum, minimum, maximum or average.
public final class StreamReduceNode: StrategyNode
{
    override public class var name: String { "Stream Reduce" }
    override public class var nodeType: Node.NodeType { .Streams }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String { "Reduces Stream to one element on the GPU: the Sum, Minimum, Maximum or Average of its elements, component by component. An empty stream sums to one zero and has no minimum, maximum or average, giving an empty stream. Average takes Float and vector streams; Int sums are 32-bit and wrap past ±2,147,483,647, never passing through Float. Choose the element type in Settings." }

    override public class var strategyOptions: [any NodeStrategyOption] { [PortType.Float, PortType.Int, PortType.Vector2, PortType.Vector3, PortType.Vector4] }

    override public class func registerPorts(context: Context) -> [(name: String, port: Port)]
    {
        super.registerPorts(context: context) + [
            ("inputOperation", ParameterPort(parameter: StringParameter("Operation", StreamReduceOperation.sum.rawValue,
                                                                        StreamReduceOperation.allCases.map(\.rawValue), .dropdown,
                                                                        "What to make of the elements"))),
        ]
    }

    public var inputOperation: ParameterPort<String> { port(named: "inputOperation") }

    public var operation: StreamReduceOperation
    {
        get { StreamReduceOperation(rawValue: inputOperation.value ?? "") ?? .sum }
        set { inputOperation.value = newValue.rawValue }
    }

    public var elementType: PortType { strategyOption(as: PortType.self) ?? .Float }

    private static let functionNames = [StreamReduction.streamFunctionName, StreamReduction.partialsFunctionName, "streamReduceFinish"]

    private let kernel = ComputeKernel()
    private var kernelChanged = true
    private lazy var placeholder: MTLBuffer? = context.device.makeBuffer(length: 16, options: .storageModeShared)
    private var emptyAttribute: PublishedAttribute?
    private var layoutScratch = ContiguousArray<StreamKernel.Layout>()

    /// Set while the operation doesn't take the element type: Average of Int.
    private var operationStatus: NodeStatus?
    private var resolvedInput: (any GPUStreamPort)?
    private var resolvedOutput: (any GPUStreamPort)?

    override public func rebuildPorts(forStrategy strategy: (any NodeStrategyOption)?)
    {
        super.rebuildPorts(forStrategy: strategy)
        guard let elementType = strategy as? PortType else { return }

        addOrReplaceDynamicPortPreservingIdentity(name: "inputStream", displayName: "Stream", portType: .Stream(elementType: elementType),
                                                  kind: .Inlet, description: "The stream to reduce")
        addOrReplaceDynamicPortPreservingIdentity(name: "outputStream", displayName: "Result", portType: .Stream(elementType: elementType),
                                                  kind: .Outlet, description: "One element: what the operation makes of Stream; none for the minimum, maximum or average of an empty stream")

        let portOrder = ["inputOperation", "inputStream", "outputStream"]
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

    override public func deriveStatuses() -> [NodeStatus]
    {
        [kernel.failure.map { NodeStatus.error($0) }, operationStatus].compactMap { $0 }
    }

    private func setOperationStatus(_ status: NodeStatus?)
    {
        guard status != operationStatus else { return }
        operationStatus = status
        invalidatePresentation()
    }

    static func kernelSource(for elementType: PortType) -> String
    {
        let fields = [StreamKernelField(name: "a", elementType: elementType)]
        return StreamReduction.source(elementType: elementType, kernels: """
        // The result and its count: one element, none for an empty stream's minimum, maximum or average.
        kernel void streamReduceFinish(constant uint &operation [[buffer(0)]],
            device FabricReduceValue *result [[buffer(1)]],
        \(StreamKernel.inputParameters(fields, firstBuffer: 2))
            device const FabricReduceValue *total [[buffer(10)]],
            device uint *arguments [[buffer(12)]],
            uint id [[thread_position_in_grid]]) {
        \(StreamKernel.inputsInitializer(structName: "StreamReductionInputs", fields: fields))
            if (id != 0) { return; }
            const uint live = inputs.a.count();
            FabricReduceValue value = total[0];
            if (operation == \(StreamReduceOperation.average.kernelIndex)) { value = live > 0 ? value / FabricReduceValue(float(live)) : FabricReduceValue(0); }
            result[0] = value;
            fabricWriteCount(arguments, operation == \(StreamReduceOperation.sum.kernelIndex) || live > 0 ? 1u : 0u);
        }
        """)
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

        let operation = self.operation
        guard operation != .average || elementType != .Int else
        {
            setOperationStatus(.error("Average takes Float and vector streams; choose one in Settings"))
            output.clearStream()
            return
        }
        setOperationStatus(nil)
        let storage = StreamKernel.outputStorage(elementType)
        let layout = AttributeLayout(scalar: storage.scalar, components: storage.components, byteOffset: 0, byteStride: storage.byteStride)

        // A known empty stream has no minimum, maximum or average.
        if case .known(0) = stream.count, operation != .sum
        {
            if emptyAttribute?.layout != layout { emptyAttribute = PublishedAttribute(adopting: placeholder, layout: layout, count: 0) }
            if let emptyAttribute { try output.sendStream(attribute: emptyAttribute, count: .known(0)) }
            return
        }

        let allocator = context.gpuAllocator
        let capacity = stream.count.capacity
        let levels = try StreamReduction.makeLevels(capacity: capacity, elementType: elementType, allocator: allocator, label: "Stream Reduce Partials")
        let result = try allocator.makeBuffer(length: storage.byteStride, memoryClass: .gpuOnly, label: "Stream Reduce")
        let countBuffer = try StreamList.makeCountBuffer(allocator: allocator, label: "Stream Reduce Count")

        guard let encoder = commandBuffer.makeComputeCommandEncoder(), let total = levels.last else
        {
            throw FabricError(.execution(.gpu), severity: .recoverable, message: "Unable to encode Stream Reduce")
        }
        encoder.label = "Stream Reduce"
        StreamKernel.bind(streams: [stream], encoder: encoder, firstBuffer: 2, placeholder: placeholder, layouts: &layoutScratch)
        StreamReduction.encode(operation.reduction, capacity: capacity, levels: levels, encoder: encoder, stream: pipelines[0], partials: pipelines[1])

        var finishOperation = operation.kernelIndex
        encoder.setComputePipelineState(pipelines[2])
        encoder.setBytes(&finishOperation, length: 4, index: 0)
        encoder.setBuffer(result, offset: 0, index: 1)
        encoder.setBuffer(total, offset: 0, index: 10)
        encoder.setBuffer(countBuffer, offset: 0, index: 12)
        encoder.dispatchThreads(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
        encoder.endEncoding()

        // A known count gives a known one; a GPU-written one, the record the finish wrote.
        let count: GPUStreamCount
        switch stream.count
        {
        case .known: count = .known(1)
        case .gpu: count = .gpu(try PointsDrawArguments(buffer: countBuffer, offset: 0), capacity: 1)
        }
        try output.sendStream(attribute: PublishedAttribute(adopting: result, layout: layout, count: 1), count: count)
    }
}
