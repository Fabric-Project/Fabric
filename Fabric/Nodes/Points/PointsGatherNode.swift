//
//  PointsGatherNode.swift
//  Fabric
//

import Foundation
import Metal
import Satin
import simd

/// Gathers every attribute of points by an Index Stream on the GPU, so each point keeps its own
/// color, size and the rest: the physical reorder that Points Sort's order, or any indices, leave
/// to whoever needs it, such as Points to Line Geometry, which strokes points in their stored order.
public final class PointsGatherNode: Node
{
    override public class var name: String { "Points Gather" }
    override public class var nodeType: Node.NodeType { .Points }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String { "Makes points on the GPU whose every attribute is the original points' at the places Indices names, with the indices' count: sort points by Points Sort's order, shuffle, reverse, repeat or pick them out, each keeping its own color, size and the rest. An index that names no point, -1 included, gives zeros. For drawing in an order, wiring the indices into Geometry Compose's Connectivity copies nothing." }

    override public class func registerPorts(context: Context) -> [(name: String, port: Port)]
    {
        super.registerPorts(context: context) + [
            ("inputPoints", NodePort<Satin.Points>(name: "Points", kind: .Inlet, description: "The points to gather from")),
            ("inputIndices", NodePort<GPUStream<Int>>(name: "Indices", kind: .Inlet, description: "The point each output point comes from")),
            ("outputPoints", NodePort<Satin.Points>(name: "Points", kind: .Outlet, description: "One point per index, every attribute moved along")),
        ]
    }

    public var inputPoints: NodePort<Satin.Points> { port(named: "inputPoints") }
    public var inputIndices: NodePort<GPUStream<Int>> { port(named: "inputIndices") }
    public var outputPoints: NodePort<Satin.Points> { port(named: "outputPoints") }

    private let kernel = ComputeKernel()
    private var kernelChanged = true
    private var executionStatus: NodeStatus?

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
        guard kernelJustChanged || inputPoints.valueDidChange || inputIndices.valueDidChange else { return }

        guard let points = inputPoints.value, let indices = inputIndices.value, let pipeline = kernel.pipelines?.first else
        {
            setExecutionStatus(nil)
            outputPoints.send(nil)
            return
        }

        let pointsCount: GPUStreamCount = points.drawArguments.map { .gpu($0, capacity: points.count) } ?? .known(points.count)
        let capacity = indices.count.capacity
        var gathered: [(AttributeName, PublishedAttribute)] = []
        for (name, attribute) in points.attributes
        {
            gathered.append((name, try StreamGatherKernel.gather(pipeline: pipeline, input: attribute, inputCount: pointsCount, indices: indices,
                                                                 mode: .indices, offset: 0, capacity: capacity, label: "Points Gather",
                                                                 commandBuffer: commandBuffer, allocator: context.gpuAllocator)))
        }
        // The indices' count is the points': one a GPU pass wrote draws just that many.
        let drawArguments: PointsDrawArguments?
        switch indices.count
        {
        case .known: drawArguments = nil
        case let .gpu(arguments, _): drawArguments = arguments
        }
        do
        {
            outputPoints.send(try Satin.Points(attributes: gathered, bounds: points.bounds, drawArguments: drawArguments), force: true)
            setExecutionStatus(nil)
        }
        catch
        {
            setExecutionStatus(.error("These points can't be gathered: \(error)"))
            outputPoints.send(nil)
        }
    }
}
