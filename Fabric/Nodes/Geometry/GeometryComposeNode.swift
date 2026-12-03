//
//  GeometryComposeNode.swift
//  Fabric
//

import Foundation
import Satin
import Metal
import simd

/// Composes geometry from published Points and, optionally, their Connectivity, binding their
/// attributes without copying them, for any material: point sprites sized by a Sizes attribute,
/// lines, or triangles. The inverse of Geometry Decompose.
public final class GeometryComposeNode: BaseGeometryNode
{
    override public class var name: String { "Geometry Compose" }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }

    override public class var nodeDescription: String { "Draws points as geometry for any material: as points, sized by their Sizes, or as lines or triangles through them, in order or in the order Connectivity gives. Connectivity is a stream of point indices with its own count: six indices draw two triangles from four points, and -1 restarts a Line Strip or Triangle Strip. Unwired, every point is drawn in order; wired but empty, nothing is. Their attributes are bound as they are, without copying. The inverse of Geometry Decompose." }

    override public class func registerPorts(context: Context) -> [(name: String, port: Port)]
    {
        [
            ("inputPoints", NodePort<Satin.Points>(name: "Points", kind: .Inlet, description: "The points to draw")),
            ("inputConnectivity", NodePort<GPUStream<Int>>(name: "Connectivity", kind: .Inlet, description: "Which points to draw, in order, by index, with -1 restarting a strip. Unwired, every point in order")),
        ] + super.registerPorts(context: context)
    }

    public var inputPoints: NodePort<Satin.Points> { port(named: "inputPoints") }
    public var inputConnectivity: NodePort<GPUStream<Int>> { port(named: "inputConnectivity") }

    public required init(context: Context)
    {
        super.init(context: context)
        inputPrimitiveType.value = "Point"
    }

    public required init(from decoder: any Decoder) throws
    {
        try super.init(from: decoder)
    }

    override public var geometry: Geometry { _geometry }

    private lazy var _geometry = Geometry(context: self.context, primitiveType: self.primitiveType())

    private let indexPreparation = ComputeKernel()

    /// Compiles the index preparation here, never in `execute`.
    override public func enableExecution(renderer: GraphRenderer) throws
    {
        indexPreparation.compile(source: GPUIndexPreparation.source, functionNames: GPUIndexPreparation.functionNames, device: context.device)
        invalidatePresentation()
        try super.enableExecution(renderer: renderer)
    }

    override public func disableExecution(renderer: GraphRenderer) throws
    {
        indexPreparation.release()
        try super.disableExecution(renderer: renderer)
    }

    /// Why the last points weren't drawn, other than an index preparation that didn't compile.
    private var executionStatus: NodeStatus?

    override public func deriveStatuses() -> [NodeStatus]
    {
        [indexPreparation.failure.map { NodeStatus.error($0) }, executionStatus].compactMap { $0 }
    }

    private func setExecutionStatus(_ status: NodeStatus?)
    {
        guard status != executionStatus else { return }
        executionStatus = status
        invalidatePresentation()
    }

    private enum ConnectivityProblem: Error
    {
        case notYetAvailable
        case notCompiled
        case layout
        case outOfRange(index: Int, value: Int)

        var message: String
        {
            switch self
            {
            case .notYetAvailable: return "Connectivity is wired but has no value yet, so nothing is drawn"
            case .notCompiled: return "Connectivity a GPU pass wrote can't be checked until the index preparation compiles"
            case .layout: return "Connectivity must be one Int per index"
            case let .outOfRange(index, value): return "Connectivity index \(index) is \(value), which names no point (-1 restarts a Line Strip or Triangle Strip only)"
            }
        }
    }

    /// What the last Connectivity was checked or prepared against, and what it gave, so indices that
    /// haven't changed aren't checked again when only the points do. Published attributes and GPU
    /// counts never change once published, so their identity is enough.
    private struct CheckedConnectivity
    {
        let indices: PublishedAttribute
        let indexCount: GPUStreamCount
        let pointCount: Int
        let pointDrawArguments: PointsDrawArguments?
        let restarts: Bool
        let result: (indices: ElementBuffer, drawArguments: IndexedDrawArguments?)

        func matches(_ stream: GPUStream<Int>, points: Satin.Points, restarts: Bool) -> Bool
        {
            let sameDrawArguments = pointDrawArguments.map { points.drawArguments?.isSameRecord(as: $0) ?? false } ?? (points.drawArguments == nil)
            return indices === stream.attribute && indexCount == stream.count && pointCount == points.count
                && sameDrawArguments && self.restarts == restarts
        }
    }

    private var checkedConnectivity: CheckedConnectivity?

    /// The indices to draw `points` by, and the arguments counting them when a GPU pass prepared them;
    /// nil to draw every point in order, when Connectivity is unwired. -1 restarts a strip primitive,
    /// and only one. Packed indices the CPU wrote and counted are checked here and drawn as they are.
    /// Any others are packed and checked on the GPU, in graph order, and draw nothing when one names no
    /// point: there is no status for those without a readback.
    private func connectivity(for points: Satin.Points, commandBuffer: MTLCommandBuffer) throws -> (indices: ElementBuffer, drawArguments: IndexedDrawArguments?)?
    {
        guard inputConnectivity.published || !inputConnectivity.connections.isEmpty else { return nil }
        guard let stream = inputConnectivity.value else { throw ConnectivityProblem.notYetAvailable }
        let restarts = geometry.primitiveType == .lineStrip || geometry.primitiveType == .triangleStrip
        if let checkedConnectivity, checkedConnectivity.matches(stream, points: points, restarts: restarts)
        {
            return checkedConnectivity.result
        }
        let result = try checkedIndices(stream, points: points, restarts: restarts, commandBuffer: commandBuffer)
        checkedConnectivity = CheckedConnectivity(indices: stream.attribute, indexCount: stream.count, pointCount: points.count,
                                                  pointDrawArguments: points.drawArguments, restarts: restarts, result: result)
        return result
    }

    /// `stream` checked against `points`: on the CPU and drawn as it is, or prepared on the GPU.
    private func checkedIndices(_ stream: GPUStream<Int>, points: Satin.Points, restarts: Bool,
                                commandBuffer: MTLCommandBuffer) throws -> (indices: ElementBuffer, drawArguments: IndexedDrawArguments?)
    {
        let layout = stream.attribute.layout

        // An int32 index list is the uint32 one Metal reads, with -1 its restart value.
        if case let .known(count) = stream.count, stream.attribute.isCPUWritten,
           layout.scalar == .int32, layout.components == 1, layout.byteStride == 4, layout.byteOffset % 4 == 0
        {
            let contents = UnsafeRawPointer(stream.attribute.buffer.contents())
            for index in 0 ..< count
            {
                let value = Int(contents.load(fromByteOffset: layout.byteOffset + index * 4, as: Int32.self))
                guard (value == -1 && restarts) || (value >= 0 && value < points.count) else
                {
                    throw ConnectivityProblem.outOfRange(index: index, value: value)
                }
            }
            return (ElementBuffer(adopting: stream.attribute.buffer, type: .uint32, count: count, byteOffset: layout.byteOffset), nil)
        }

        guard let compiled = indexPreparation.pipelines, let pipelines = GPUIndexPreparation.Pipelines(compiled) else
        {
            throw ConnectivityProblem.notCompiled
        }
        let indexCount: PointsDrawArguments?
        switch stream.count
        {
        case .known: indexCount = nil
        case let .gpu(arguments, _): indexCount = arguments
        }
        do
        {
            let prepared = try GPUIndexPreparation.encode(indices: stream.attribute, capacity: stream.count.capacity, indexCount: indexCount,
                                                          pointCount: points.count, pointDrawArguments: points.drawArguments,
                                                          allowsRestart: restarts, pipelines: pipelines,
                                                          commandBuffer: commandBuffer, allocator: context.gpuAllocator)
            return (prepared.indices, prepared.drawArguments)
        }
        catch GPUIndexPreparation.PreparationError.unsupportedLayout
        {
            throw ConnectivityProblem.layout
        }
    }

    override public func execute(renderer: GraphRenderer,
                                 executionInfo: GraphExecutionInfo,
                                 renderPassDescriptor: MTLRenderPassDescriptor,
                                 commandBuffer: MTLCommandBuffer) throws
    {
        let primitiveChanged = inputPrimitiveType.valueDidChange
        var shouldOutput = evaluate(geometry: geometry, atTime: executionInfo.timing.time)

        guard let points = inputPoints.value else
        {
            setExecutionStatus(nil)
            if inputPoints.valueDidChange { outputGeometry.send(nil, force: true) }
            return
        }

        if inputPoints.valueDidChange || inputConnectivity.valueDidChange || primitiveChanged
        {
            do
            {
                let connected = try connectivity(for: points, commandBuffer: commandBuffer)
                geometry.setPoints(points, indices: connected?.indices, indexedDrawArguments: connected?.drawArguments)
                setExecutionStatus(nil)
                shouldOutput = true
            }
            catch let problem as ConnectivityProblem
            {
                setExecutionStatus(.error(problem.message))
                outputGeometry.send(nil, force: true)
                return
            }
        }

        if shouldOutput
        {
            outputGeometry.send(geometry, force: true)
        }
    }
}
