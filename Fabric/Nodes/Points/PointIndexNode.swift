//
//  PointIndexNode.swift
//  Fabric
//

import Foundation
import Satin
import Metal
import simd

/// Each point's index, as streams matched to the points: Index counts 0, 1, 2… as Ints, and Fraction runs
/// from 0 at the first point to 1 at the last. Points a GPU pass counted give streams that carry that
/// count, and Fraction spans only the points it counted.
public final class PointIndexNode: Node
{
    override public class var name: String { "Points Index" }
    override public class var nodeType: Node.NodeType { .Streams }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String { "Each point's index as a stream, one element per point: Index counts 0, 1, 2… as Ints, the same as Stream Index gives, and Fraction runs from 0 at the first point to 1 at the last. Feed them to Stream Math, Stream Noise or Points Set Attribute, to color or size points by where they are in order." }

    override public class func registerPorts(context: Context) -> [(name: String, port: Port)]
    {
        super.registerPorts(context: context) + [
            ("inputPoints", NodePort<Satin.Points>(name: "Points", kind: .Inlet, description: "The points to number")),
            ("outputIndex", NodePort<GPUStream<Int>>(name: "Index", kind: .Outlet, description: "Each point's index: 0, 1, 2…")),
            ("outputFraction", NodePort<GPUStream<Float>>(name: "Fraction", kind: .Outlet, description: "Each point's place from 0 at the first to 1 at the last")),
        ]
    }

    public var inputPoints: NodePort<Satin.Points> { port(named: "inputPoints") }
    public var outputIndex: NodePort<GPUStream<Int>> { port(named: "outputIndex") }
    public var outputFraction: NodePort<GPUStream<Float>> { port(named: "outputFraction") }

    private let indexFractions = StreamIndexFractions()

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
        guard inputPoints.valueDidChange else { return }

        let count: GPUStreamCount? = inputPoints.value.map { points in
            points.drawArguments.map { .gpu($0, capacity: points.count) } ?? .known(points.count)
        }
        guard let count else
        {
            outputIndex.send(nil)
            outputFraction.send(nil)
            return
        }

        outputIndex.send(try indexFractions.index(count: count, allocator: context.gpuAllocator))
        outputFraction.send(try indexFractions.fraction(count: count, allocator: context.gpuAllocator, label: Self.name, commandBuffer: commandBuffer))
    }
}
