//
//  PointsCountNode.swift
//  Fabric
//

import Foundation
import Metal
import Satin
import simd

/// Points' count and capacity as Ints on the CPU: the capacity at once, and the count at once when
/// the CPU knows it, or read back when a GPU pass wrote it.
public final class PointsCountNode: Node, NodeExecutionPolicy
{
    override public class var name: String { "Points Count" }
    override public class var nodeType: Node.NodeType { .Points }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String { "Outputs points' Count, how many draw, and their Capacity, the most they can hold, as Ints. A count a GPU pass wrote is read back: Execution Policy chooses whether that waits for the GPU in the same frame (Synchronous) or arrives a frame later (Asynchronous)." }

    override public class func registerPorts(context: Context) -> [(name: String, port: Port)]
    {
        super.registerPorts(context: context) + [
            ("inputPoints", NodePort<Satin.Points>(name: "Points", kind: .Inlet, description: "The points to count")),
            ("inputResultDelivery", Node.ExecutionPolicy.parameterPort(
                "For a count the GPU wrote: Synchronous waits for the GPU in the same frame; Asynchronous sends it in a later frame, once the GPU is done", startingWith: .asynchronous)),
            ("outputCount", NodePort<Int>(name: "Count", kind: .Outlet, description: "How many points draw")),
            ("outputCapacity", NodePort<Int>(name: "Capacity", kind: .Outlet, description: "The most points they can hold")),
        ]
    }

    public var inputPoints: NodePort<Satin.Points> { port(named: "inputPoints") }
    public var inputResultDelivery: ParameterPort<String> { port(named: "inputResultDelivery") }
    public var outputCount: NodePort<Int> { port(named: "outputCount") }
    public var outputCapacity: NodePort<Int> { port(named: "outputCapacity") }

    public var executionPolicy: ExecutionPolicy
    {
        get { ExecutionPolicy(label: inputResultDelivery.value) }
        set { inputResultDelivery.value = newValue.label }
    }

    private var previousDeliveryMode: ExecutionPolicy?
    /// Whether the last points' count was one a GPU pass wrote, which Synchronous waits for.
    private var readsGPUCount = false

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
        guard modeChanged || inputPoints.valueDidChange else { return }

        guard let points = inputPoints.value else
        {
            cancelPendingCompletions()
            setReadsGPUCount(false)
            outputCount.send(nil)
            outputCapacity.send(nil)
            return
        }
        let count: GPUStreamCount = points.drawArguments.map { .gpu($0, capacity: points.count) } ?? .known(points.count)
        setReadsGPUCount(points.drawArguments != nil)
        try GPUCountReadback.send(count, policy: mode, from: self, count: outputCount, capacity: outputCapacity,
                                  renderer: renderer, commandBuffer: commandBuffer)
    }
}
