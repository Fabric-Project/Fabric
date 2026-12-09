//
//  StreamIndexNode.swift
//  Fabric
//

import Foundation
import Metal
import Satin
import simd

/// Gives each element of a stream its index, 0, 1, 2 and so on, as an Int stream with the same
/// count, a GPU-written one included: Connectivity that draws points in order, or an index to
/// compute with. Fraction runs from 0 at the first element to 1 at the last, as Points Index's does.
/// The indices are made once per capacity and reused while it stays the same, as Points Index's are.
public final class StreamIndexNode: StrategyNode
{
    override public class var name: String { "Stream Index" }
    override public class var nodeType: Node.NodeType { .Streams }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String { "Gives each element of Stream its index, 0, 1, 2 and so on, as an Int stream with the same count, a count the GPU wrote included: Connectivity that draws points in order, or an index to compute with. Fraction runs from 0 at the first element to 1 at the last, spanning only the elements a GPU count holds. Choose the element type in Settings." }

    override public class var strategyOptions: [any NodeStrategyOption] { PortType.streamElementTypes }

    override public class func registerPorts(context: Context) -> [(name: String, port: Port)]
    {
        super.registerPorts(context: context) + [
            ("outputIndex", NodePort<GPUStream<Int>>(name: "Index", kind: .Outlet, description: "Each element's index, with the stream's count")),
            ("outputFraction", NodePort<GPUStream<Float>>(name: "Fraction", kind: .Outlet, description: "Each element's place from 0 at the first to 1 at the last")),
        ]
    }

    public var outputIndex: NodePort<GPUStream<Int>> { port(named: "outputIndex") }
    public var outputFraction: NodePort<GPUStream<Float>> { port(named: "outputFraction") }

    public var elementType: PortType { strategyOption(as: PortType.self) ?? .Float }

    private let indexFractions = StreamIndexFractions()
    /// Resolved when the element type changes, so execution looks up nothing.
    private var resolvedInput: (any GPUStreamPort)?

    override public func rebuildPorts(forStrategy strategy: (any NodeStrategyOption)?)
    {
        super.rebuildPorts(forStrategy: strategy)
        guard let elementType = strategy as? PortType else { return }

        addOrReplaceDynamicPortPreservingIdentity(name: "inputStream", displayName: "Stream", portType: .Stream(elementType: elementType),
                                                  kind: .Inlet, description: "The stream whose elements to number")
        let portOrder = ["inputStream", "outputIndex", "outputFraction"]
        let reordered: [Port] = portOrder.compactMap { name in let port: Port? = findPort(named: name); return port }
        if reordered.count == ports.count { reorderPorts(reordered) }
        let input: Port? = findPort(named: "inputStream")
        resolvedInput = input as? any GPUStreamPort
    }

    override public func enableExecution(renderer: GraphRenderer) throws
    {
        indexFractions.compile(device: context.device)
        invalidatePresentation()
        try super.enableExecution(renderer: renderer)
    }

    override public func disableExecution(renderer: GraphRenderer) throws
    {
        indexFractions.release()
        try super.disableExecution(renderer: renderer)
    }

    override public func deriveStatuses() -> [NodeStatus]
    {
        indexFractions.failure.map { [NodeStatus.error($0)] } ?? []
    }

    override public func execute(renderer: GraphRenderer,
                                 executionInfo: GraphExecutionInfo,
                                 renderPassDescriptor: MTLRenderPassDescriptor,
                                 commandBuffer: MTLCommandBuffer) throws
    {
        let input: Port? = findPort(named: "inputStream")
        guard input?.valueDidChange == true else { return }
        guard let stream = resolvedInput?.currentStream else
        {
            outputIndex.send(nil)
            outputFraction.send(nil)
            return
        }

        outputIndex.send(try indexFractions.index(count: stream.count, allocator: context.gpuAllocator))
        outputFraction.send(try indexFractions.fraction(count: stream.count, allocator: context.gpuAllocator, label: Self.name, commandBuffer: commandBuffer))
    }
}
