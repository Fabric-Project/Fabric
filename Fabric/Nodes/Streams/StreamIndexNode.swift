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
/// compute with. The indices are made once per capacity and reused while it stays the same.
public final class StreamIndexNode: StrategyNode
{
    override public class var name: String { "Stream Index" }
    override public class var nodeType: Node.NodeType { .Streams }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String { "Gives each element of Stream its index, 0, 1, 2 and so on, as an Int stream with the same count, a count the GPU wrote included: Connectivity that draws points in order, or an index to compute with. Choose the element type in Settings." }

    override public class var strategyOptions: [any NodeStrategyOption] { PortType.streamElementTypes }

    override public class func registerPorts(context: Context) -> [(name: String, port: Port)]
    {
        super.registerPorts(context: context) + [
            ("outputIndices", NodePort<GPUStream<Int>>(name: "Indices", kind: .Outlet, description: "Each element's index, with the stream's count")),
        ]
    }

    public var outputIndices: NodePort<GPUStream<Int>> { port(named: "outputIndices") }

    public var elementType: PortType { strategyOption(as: PortType.self) ?? .Float }

    /// The indices 0 ..< capacity, kept while the capacity stays.
    private var sequence: PublishedAttribute?
    /// Resolved when the element type changes, so execution looks up nothing.
    private var resolvedInput: (any GPUStreamPort)?

    override public func rebuildPorts(forStrategy strategy: (any NodeStrategyOption)?)
    {
        super.rebuildPorts(forStrategy: strategy)
        guard let elementType = strategy as? PortType else { return }

        addOrReplaceDynamicPortPreservingIdentity(name: "inputStream", displayName: "Stream", portType: .Stream(elementType: elementType),
                                                  kind: .Inlet, description: "The stream whose elements to number")
        let portOrder = ["inputStream", "outputIndices"]
        let reordered: [Port] = portOrder.compactMap { name in let port: Port? = findPort(named: name); return port }
        if reordered.count == ports.count { reorderPorts(reordered) }
        let input: Port? = findPort(named: "inputStream")
        resolvedInput = input as? any GPUStreamPort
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
            outputIndices.send(nil)
            return
        }

        let capacity = stream.count.capacity
        if sequence?.count != capacity
        {
            sequence = try Int.publishStream(ContiguousArray(0 ..< capacity), allocator: context.gpuAllocator).attribute
        }
        guard let sequence else { return }
        outputIndices.send(try GPUStream(attribute: sequence, count: stream.count))
    }
}
