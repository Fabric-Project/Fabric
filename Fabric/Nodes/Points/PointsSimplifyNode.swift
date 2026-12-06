//
//  PointsSimplifyNode.swift
//  Fabric
//

import Foundation
import Metal
import Satin
import simd

/// Douglas-Peucker on the GPU: drops the points a stroke can lose while staying within Tolerance of
/// its original, keeping every attribute of the rest, and says per point whether it was kept. Poly
/// Line Simplify does the same on the CPU for 2D arrays.
public final class PointsSimplifyNode: Node
{
    override public class var name: String { "Points Simplify" }
    override public class var nodeType: Node.NodeType { .Points }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String { "Simplifies each stroke on the GPU by Douglas-Peucker: keeps its first and last points, then the point furthest from the line between them while it is further than Tolerance, and again either side, so the kept points stay within Tolerance of the original stroke, in 3D. Every attribute of a kept point is kept with it, strokes still start where they did, and a closed stroke stays closed. Keep is true for each kept point, one per input point, for other streams to follow with Stream Compact. A stroke that needs more than 32 rounds of splitting also keeps every point still beyond Tolerance of its line. Poly Line Simplify does the same on the CPU for 2D arrays." }

    override public class func registerPorts(context: Context) -> [(name: String, port: Port)]
    {
        super.registerPorts(context: context) + [
            ("inputPoints", NodePort<Satin.Points>(name: "Points", kind: .Inlet, description: "The points to simplify, in strokes that break where a point's strokeStart is set")),
            ("inputTolerance", ParameterPort(parameter: FloatParameter("Tolerance", 0.01, 0.0, 1000.0, .inputfield, "How far, in world units, the simplified strokes may stray from the original. 0 drops only points exactly on the line between their neighbours"))),
            ("outputPoints", NodePort<Satin.Points>(name: "Points", kind: .Outlet, description: "The kept points, in order, every attribute kept with them")),
            ("outputKeep", NodePort<GPUStream<Bool>>(name: "Keep", kind: .Outlet, description: "Whether each input point was kept, one per input point")),
        ]
    }

    public var inputPoints: NodePort<Satin.Points> { port(named: "inputPoints") }
    public var inputTolerance: ParameterPort<Float> { port(named: "inputTolerance") }
    public var outputPoints: NodePort<Satin.Points> { port(named: "outputPoints") }
    public var outputKeep: NodePort<GPUStream<Bool>> { port(named: "outputKeep") }

    private static let functionNames = PointsSimplifyKernel.functionNames + StreamGatherKernel.functionNames

    private let kernel = ComputeKernel()
    private var kernelChanged = true
    private var executionStatus: NodeStatus?

    override public func enableExecution(renderer: GraphRenderer) throws
    {
        kernel.compile(source: PointsSimplifyKernel.source + "\n" + StreamGatherKernel.source, functionNames: Self.functionNames, device: context.device)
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

    private func sendNothing()
    {
        outputPoints.send(nil)
        outputKeep.send(nil)
    }

    override public func execute(renderer: GraphRenderer,
                                 executionInfo: GraphExecutionInfo,
                                 renderPassDescriptor: MTLRenderPassDescriptor,
                                 commandBuffer: MTLCommandBuffer) throws
    {
        let kernelJustChanged = kernelChanged
        kernelChanged = false
        guard kernelJustChanged || inputPoints.valueDidChange || inputTolerance.valueDidChange else { return }

        guard let points = inputPoints.value, let compiled = kernel.pipelines,
              let pipelines = PointsSimplifyKernel.Pipelines(Array(compiled.dropLast(StreamGatherKernel.functionNames.count))),
              let gatherPipeline = compiled.last
        else
        {
            setExecutionStatus(nil)
            sendNothing()
            return
        }

        do
        {
            guard let simplified = try PointsSimplifyKernel.encode(points: points, tolerance: inputTolerance.value ?? 0.01, pipelines: pipelines,
                                                                   commandBuffer: commandBuffer, allocator: context.gpuAllocator)
            else
            {
                setExecutionStatus(nil)
                sendNothing()
                return
            }

            let capacity = points.count
            let pointsCount: GPUStreamCount = points.drawArguments.map { .gpu($0, capacity: capacity) } ?? .known(capacity)
            let indexCount = try PointsDrawArguments(buffer: simplified.indexCount, offset: 0)
            let indices = try GPUStream<Int>(attribute: PublishedAttribute(adopting: simplified.indices,
                                                                           layout: AttributeLayout(scalar: .int32, components: 1, byteOffset: 0,
                                                                                                   byteStride: MemoryLayout<Int32>.stride),
                                                                           count: capacity),
                                             count: .gpu(indexCount, capacity: capacity))

            var gathered: [(AttributeName, PublishedAttribute)] = []
            for (name, attribute) in points.attributes
            {
                gathered.append((name, try StreamGatherKernel.gather(pipeline: gatherPipeline, input: attribute, inputCount: pointsCount, indices: indices,
                                                                     mode: .indices, offset: 0, capacity: capacity, label: "Points Simplify",
                                                                     commandBuffer: commandBuffer, allocator: context.gpuAllocator)))
            }

            let keep = try GPUStream<Bool>(attribute: PublishedAttribute(adopting: simplified.keep,
                                                                         layout: AttributeLayout(scalar: .uint8, components: 1, byteOffset: 0, byteStride: 1),
                                                                         count: capacity),
                                           count: pointsCount)

            // Kept points lie inside the original bounds.
            outputPoints.send(try Satin.Points(attributes: gathered, bounds: points.bounds, drawArguments: indexCount), force: true)
            outputKeep.send(keep, force: true)
            setExecutionStatus(nil)
        }
        catch PointsSimplifyKernel.SimplifyError.unsupportedLayout(let attribute)
        {
            setExecutionStatus(.error("Points Simplify can't read these points' \(attribute) attribute: it needs floats for position, or uint8 for strokeStart."))
            sendNothing()
        }
        catch
        {
            setExecutionStatus(.error("These points can't be simplified: \(error)"))
            sendNothing()
        }
    }
}
