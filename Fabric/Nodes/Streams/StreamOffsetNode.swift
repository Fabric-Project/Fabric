//
//  StreamOffsetNode.swift
//  Fabric
//

import Foundation
import Metal
import Satin
import simd

/// Shifts a stream's elements along by Offset places on the GPU: element i becomes element i +
/// Offset, wrapping around the ends or holding the end element. With Stream Pairwise Distance, a
/// stream against itself offset by one gives the distance from each element to the next.
public final class StreamOffsetNode: StrategyNode
{
    override public class var name: String { "Stream Offset" }
    override public class var nodeType: Node.NodeType { .Streams }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String { "Shifts a stream's elements on the GPU: each element becomes the one Offset places along, with the same count. Wrap goes around the ends; Clamp holds the first or last element. Against the stream itself in Stream Pairwise Distance, an Offset of 1 gives the distance from each element to the next. Choose the element type in Settings." }

    static let wrap = "Wrap"
    static let clamp = "Clamp"

    override public class var strategyOptions: [any NodeStrategyOption] { PortType.streamElementTypes }

    override public class func registerPorts(context: Context) -> [(name: String, port: Port)]
    {
        super.registerPorts(context: context) + [
            ("inputOffset", ParameterPort(parameter: IntParameter("Offset", 1, .inputfield, "How many places along each element comes from; negative goes back"))),
            ("inputEnds", ParameterPort(parameter: StringParameter("Ends", Self.wrap, [Self.wrap, Self.clamp], .dropdown,
                                                                   "Wrap goes around the ends; Clamp holds the first or last element"))),
        ]
    }

    public var inputOffset: ParameterPort<Int> { port(named: "inputOffset") }
    public var inputEnds: ParameterPort<String> { port(named: "inputEnds") }

    public var elementType: PortType { strategyOption(as: PortType.self) ?? .Float }

    private let kernel = ComputeKernel()
    private var kernelChanged = true
    private lazy var placeholder: MTLBuffer? = context.device.makeBuffer(length: 16, options: .storageModeShared)
    private let emptyStreams = EmptyStreamCache()
    // Resolved when the element type changes, so execution looks up nothing.
    private var resolvedInput: (any GPUStreamPort)?
    private var resolvedOutput: (any GPUStreamPort)?

    override public func rebuildPorts(forStrategy strategy: (any NodeStrategyOption)?)
    {
        super.rebuildPorts(forStrategy: strategy)
        guard let elementType = strategy as? PortType else { return }

        let streamType = PortType.Stream(elementType: elementType)
        addOrReplaceDynamicPortPreservingIdentity(name: "inputStream", displayName: "Stream", portType: streamType,
                                                  kind: .Inlet, description: "The stream to shift")
        addOrReplaceDynamicPortPreservingIdentity(name: "outputStream", displayName: "Shifted", portType: streamType,
                                                  kind: .Outlet, description: "Each element Offset places along")
        let portOrder = ["inputStream", "inputOffset", "inputEnds", "outputStream"]
        let reordered: [Port] = portOrder.compactMap { name in let port: Port? = findPort(named: name); return port }
        if reordered.count == ports.count { reorderPorts(reordered) }

        let input: Port? = findPort(named: "inputStream")
        resolvedInput = input as? any GPUStreamPort
        let output: Port? = findPort(named: "outputStream")
        resolvedOutput = output as? any GPUStreamPort
        kernelChanged = true
    }

    override public func enableExecution(renderer: GraphRenderer) throws
    {
        kernel.compile(source: StreamGatherKernel.source, functionNames: StreamGatherKernel.functionNames, device: context.device)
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

    override public func execute(renderer: GraphRenderer,
                                 executionInfo: GraphExecutionInfo,
                                 renderPassDescriptor: MTLRenderPassDescriptor,
                                 commandBuffer: MTLCommandBuffer) throws
    {
        let kernelJustChanged = kernelChanged
        kernelChanged = false
        let inputsChanged = ports.contains { $0.kind == .Inlet && $0.valueDidChange }
        guard kernelJustChanged || inputsChanged, let output = resolvedOutput else { return }

        guard let input = resolvedInput?.currentStream, let pipeline = kernel.pipelines?.first, let placeholder else
        {
            output.clearStream()
            return
        }
        let mode: StreamGatherKernel.Mode = inputEnds.value == Self.clamp ? .clamp : .wrap
        try StreamGatherKernel.encode(pipeline: pipeline, input: input, indices: nil, mode: mode, offset: inputOffset.value ?? 0,
                                      count: input.count, output: output, label: "Stream Offset",
                                      emptyStreams: emptyStreams, placeholder: placeholder,
                                      commandBuffer: commandBuffer, allocator: context.gpuAllocator)
    }
}
