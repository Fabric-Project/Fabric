//
//  GeometryDecomposeNode.swift
//  Fabric
//

import Foundation
import Satin
import Metal
import simd

/// Takes geometry apart into published Points, with every per-vertex attribute by name, and its
/// Connectivity, a stream of point indices with its own count: the inverse of Geometry Compose.
/// Attributes already published are passed on as they are; ones the CPU builds are taken from the
/// geometry's current upload, or copied once when there is none, and kept until they change.
public final class GeometryDecomposeNode: Node
{
    override public class var name: String { "Geometry Decompose" }
    override public class var nodeType: Node.NodeType { .Geometery }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String { "Takes geometry apart into Points, with every per-vertex attribute by name, and Connectivity, a stream of point indices with its own count: six indices can draw two triangles from four points. Geometry drawn in order gives the indices 0, 1, 2 and so on, so wiring both into Geometry Compose draws it again; set Geometry Compose's Primitive to match. Edit the points with Get and Points Set Attribute, and the indices like any Int stream. Skinned geometry keeps its joints but not its pose; tessellated and posed geometry can't be taken apart." }

    override public class func registerPorts(context: Context) -> [(name: String, port: Port)]
    {
        super.registerPorts(context: context) + [
            ("inputGeometry", NodePort<Geometry>(name: "Geometry", kind: .Inlet, description: "The geometry to take apart")),
            ("outputPoints", NodePort<Satin.Points>(name: "Points", kind: .Outlet, description: "Every vertex, with each of its attributes by name")),
            ("outputConnectivity", NodePort<GPUStream<Int>>(name: "Connectivity", kind: .Outlet, description: "The point indices the geometry draws by, -1 restarting a strip")),
        ]
    }

    public var inputGeometry: NodePort<Geometry> { port(named: "inputGeometry") }
    public var outputPoints: NodePort<Satin.Points> { port(named: "outputPoints") }
    public var outputConnectivity: NodePort<GPUStream<Int>> { port(named: "outputConnectivity") }

    /// The last snapshot, so an unchanged geometry publishes nothing new.
    private var snapshot: GeometrySnapshot?
    /// The indices 0 ..< count for geometry drawn in order, kept while the count stays.
    private var sequentialIndices: PublishedAttribute?
    private var executionStatuses: [NodeStatus] = []

    override public func deriveStatuses() -> [NodeStatus]
    {
        executionStatuses
    }

    private func setExecutionStatuses(_ statuses: [NodeStatus])
    {
        guard statuses != executionStatuses else { return }
        executionStatuses = statuses
        invalidatePresentation()
    }

    override public func execute(renderer: GraphRenderer,
                                 executionInfo: GraphExecutionInfo,
                                 renderPassDescriptor: MTLRenderPassDescriptor,
                                 commandBuffer: MTLCommandBuffer) throws
    {
        guard inputGeometry.valueDidChange else { return }
        guard let geometry = inputGeometry.value else
        {
            snapshot = nil
            setExecutionStatuses([])
            outputPoints.send(nil)
            outputConnectivity.send(nil)
            return
        }

        let taken: GeometrySnapshot
        do
        {
            taken = try geometry.snapshot(reusing: snapshot, allocator: context.gpuAllocator)
        }
        catch let problem as GeometrySnapshotError
        {
            snapshot = nil
            setExecutionStatuses([.error(Self.message(for: problem))])
            outputPoints.send(nil)
            outputConnectivity.send(nil)
            return
        }
        // The same snapshot as last time: its values are already out.
        guard taken.points != snapshot?.points || taken.indices !== snapshot?.indices else { return }
        snapshot = taken

        var statuses: [NodeStatus] = []
        if !taken.leftOut.isEmpty
        {
            statuses.append(.warning("Left out, as Points can't carry them: \(taken.leftOut.map { $0.shaderName ?? "\($0)" }.joined(separator: ", "))"))
        }
        if taken.leftOutPose
        {
            statuses.append(.warning("The geometry's pose isn't taken apart: its joints are, so its points draw unposed"))
        }
        setExecutionStatuses(statuses)

        outputPoints.send(taken.points, force: true)
        outputConnectivity.send(try connectivity(of: taken), force: true)
    }

    /// The snapshot's indices as a stream, counted as the geometry counts them; for geometry drawn in
    /// order, the indices 0, 1, 2 and so on, with the points' own count, so wiring both outputs into
    /// Geometry Compose draws the same. Those are made once per point count.
    private func connectivity(of taken: GeometrySnapshot) throws -> GPUStream<Int>?
    {
        if let indices = taken.indices
        {
            guard let arguments = taken.indexedDrawArguments else
            {
                return try GPUStream(attribute: indices, count: .known(indices.count))
            }
            return try GPUStream(attribute: indices,
                                 count: .gpu(try PointsDrawArguments(buffer: arguments.buffer, offset: arguments.offset), capacity: indices.count))
        }

        let points = taken.points
        if sequentialIndices?.count != points.count
        {
            sequentialIndices = try Int.publishStream(ContiguousArray(0 ..< points.count), allocator: context.gpuAllocator).attribute
        }
        guard let sequentialIndices else { return nil }
        // Points a GPU pass counted are drawn up to that count, so their indices are too.
        let count: GPUStreamCount = points.drawArguments.map { .gpu($0, capacity: points.count) } ?? .known(points.count)
        return try GPUStream(attribute: sequentialIndices, count: count)
    }

    private static func message(for problem: GeometrySnapshotError) -> String
    {
        switch problem
        {
        case .tessellated: return "Tessellated geometry is made by the GPU as it draws, so there are no points to take apart"
        case .posed: return "A posed view draws another geometry in its own pose; take the source geometry apart instead"
        case .missingPosition: return "The geometry has no positions"
        case let .indexOutOfRange(position, value): return "Index \(position) is \(value), too large for a stream of Ints"
        case .gpuShortIndices: return "The geometry's 16-bit indices are on the GPU only, and can't be widened without a GPU pass yet"
        }
    }
}
