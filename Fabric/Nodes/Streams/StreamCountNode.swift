//
//  StreamCountNode.swift
//  Fabric
//

import Foundation
import Metal
import Satin
import simd

/// A stream's count and capacity as Ints on the CPU: the capacity at once, and the count at once
/// when the CPU knows it, or read back when a GPU pass wrote it.
public final class StreamCountNode: StrategyNode, NodeExecutionPolicy
{
    override public class var name: String { "Stream Count" }
    override public class var nodeType: Node.NodeType { .Streams }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String { "Outputs a stream's Count, its valid elements, and its Capacity, the most it can hold, as Ints. A count a GPU pass wrote, such as Stream Emit's or Stream Compact's, is read back: Execution Policy chooses whether that waits for the GPU in the same frame (Synchronous) or arrives a frame later (Asynchronous). Choose the element type in Settings." }

    override public class var strategyOptions: [any NodeStrategyOption] { PortType.streamElementTypes }

    override public class func registerPorts(context: Context) -> [(name: String, port: Port)]
    {
        super.registerPorts(context: context) + [
            ("inputResultDelivery", Node.ExecutionPolicy.parameterPort(
                "For a count the GPU wrote: Synchronous waits for the GPU in the same frame; Asynchronous sends it in a later frame, once the GPU is done", startingWith: .asynchronous)),
            ("outputCount", NodePort<Int>(name: "Count", kind: .Outlet, description: "How many elements are valid")),
            ("outputCapacity", NodePort<Int>(name: "Capacity", kind: .Outlet, description: "The most elements the stream can hold")),
        ]
    }

    public var inputResultDelivery: ParameterPort<String> { port(named: "inputResultDelivery") }
    public var outputCount: NodePort<Int> { port(named: "outputCount") }
    public var outputCapacity: NodePort<Int> { port(named: "outputCapacity") }

    public var executionPolicy: ExecutionPolicy
    {
        get { ExecutionPolicy(label: inputResultDelivery.value) }
        set { inputResultDelivery.value = newValue.label }
    }

    public var elementType: PortType { strategyOption(as: PortType.self) ?? .Float }

    private var previousDeliveryMode: ExecutionPolicy?
    /// Whether the last stream's count was one a GPU pass wrote, which Synchronous waits for.
    private var readsGPUCount = false
    // Resolved when the element type changes, so execution looks up nothing.
    private var resolvedInput: (any GPUStreamPort)?

    override public func rebuildPorts(forStrategy strategy: (any NodeStrategyOption)?)
    {
        super.rebuildPorts(forStrategy: strategy)
        guard let elementType = strategy as? PortType else { return }

        addOrReplaceDynamicPortPreservingIdentity(name: "inputStream", displayName: "Stream", portType: .Stream(elementType: elementType),
                                                  kind: .Inlet, description: "The stream to count")
        cancelPendingCompletions()
        previousDeliveryMode = nil

        let portOrder = ["inputStream", "inputResultDelivery", "outputCount", "outputCapacity"]
        let reordered: [Port] = portOrder.compactMap { name in let port: Port? = findPort(named: name); return port }
        if reordered.count == ports.count { reorderPorts(reordered) }
        let input: Port? = findPort(named: "inputStream")
        resolvedInput = input as? any GPUStreamPort
    }

    /// Synchronous says it waits, when the count is one it has to wait for.
    override public func deriveStatuses() -> [NodeStatus]
    {
        readsGPUCount && executionPolicy == .synchronous ? [.warning("Synchronous waits for the GPU each time the count changes")] : []
    }

    private func setReadsGPUCount(_ reads: Bool)
    {
        guard reads != readsGPUCount else { return }
        readsGPUCount = reads
        invalidatePresentation()
    }

    override public func stopExecution(renderer: GraphRenderer) throws
    {
        previousDeliveryMode = nil
        try super.stopExecution(renderer: renderer)
    }

    override public func execute(renderer: GraphRenderer,
                                 executionInfo: GraphExecutionInfo,
                                 renderPassDescriptor: MTLRenderPassDescriptor,
                                 commandBuffer: MTLCommandBuffer) throws
    {
        let mode = executionPolicy
        let modeChanged = previousDeliveryMode != mode
        if modeChanged
        {
            previousDeliveryMode = mode
            invalidatePresentation()
        }
        let input: Port? = findPort(named: "inputStream")
        guard modeChanged || input?.valueDidChange == true else { return }

        guard let count = resolvedInput?.currentStream?.count else
        {
            cancelPendingCompletions()
            setReadsGPUCount(false)
            outputCount.send(nil)
            outputCapacity.send(nil)
            return
        }
        if case .gpu = count { setReadsGPUCount(true) } else { setReadsGPUCount(false) }
        try GPUCountReadback.send(count, policy: mode, from: self, count: outputCount, capacity: outputCapacity,
                                  renderer: renderer, commandBuffer: commandBuffer)
    }
}
