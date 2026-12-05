import Testing
import Foundation
import Metal
import simd
@testable import Fabric
import Satin

/// Points to Sweep Geometry: a profile stream swept along Points Compose's points in a graph.
@Suite("Points to Sweep Geometry")
struct PointsToSweepGeometryTests
{
    /// A graph sweeping three points, after `configure`, run for one frame.
    private func run(harness: GraphExecutionTestHarness, configure: (PointsToSweepGeometryNode) throws -> Void) throws -> PointsToSweepGeometryNode
    {
        let graph = Graph(context: harness.context)
        let points = ComposePointsNode(context: harness.context)
        let positions = ContiguousArray<simd_float3>([[-0.6, -0.2, 0], [0, 0.3, 0], [0.6, -0.2, 0]])
        points.inputPositions.value = try GPUStream(attribute: try simd_float3.publishStream(positions, allocator: harness.context.gpuAllocator).attribute)
        let sweep = PointsToSweepGeometryNode(context: harness.context)
        sweep.inputRadius.value = 0.1
        try configure(sweep)
        let material = BasicColorMaterialNode(context: harness.context)
        let mesh = MeshNode(context: harness.context)
        for node in [points, sweep, material, mesh] as [Node] { graph.addNode(node) }
        graph.connect(points.outputPoints, to: sweep.inputPoints)
        graph.connect(sweep.outputGeometry, to: mesh.inputGeometry)
        graph.connect(material.outputMaterial, to: mesh.inputMaterial)

        let renderer = harness.graphRenderer(for: graph)
        try renderer.startExecution()
        defer { try? renderer.stopExecution() }
        _ = try harness.execute(graph: graph, executionInfo: harness.makeExecutionInfo(), drawScene: true)
        return sweep
    }

    /// The vertex count the GPU wrote for `geometry`'s draw.
    private func drawnVertexCount(_ geometry: Geometry, _ harness: GraphExecutionTestHarness) throws -> Int
    {
        guard let arguments = geometry.drawArguments,
              let shared = harness.context.device.makeBuffer(length: PointsDrawArguments.recordLength, options: .storageModeShared),
              let commandBuffer = harness.renderer.commandQueue.makeCommandBuffer(),
              let blit = commandBuffer.makeBlitCommandEncoder()
        else { throw GraphExecutionTestFailure("Failed to read the draw arguments") }
        blit.copy(from: arguments.buffer, sourceOffset: arguments.offset, to: shared, destinationOffset: 0, size: PointsDrawArguments.recordLength)
        blit.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        return Int(shared.contents().load(as: MTLDrawPrimitivesIndirectArguments.self).vertexCount)
    }

    @Test("A circle profile sweeps along Points Compose's points")
    func sweepsACircle() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 64, renderHeight: 64) else { return }
        let circle = ContiguousArray((0 ..< 8).map { index -> simd_float2 in
            let angle = Float(index) / 8 * 2 * .pi
            return [cos(angle), sin(angle)]
        })
        let sweep = try run(harness: harness) { sweep in
            sweep.inputProfile.value = try GPUStream(attribute: try simd_float2.publishStream(circle, allocator: harness.context.gpuAllocator).attribute)
        }
        #expect(sweep.status == nil, "\(String(describing: sweep.status))")
        let geometry = try #require(sweep.outputGeometry.value)
        // Every point writes nine vertices per profile point: two side triangles and a cap triangle.
        #expect(try drawnVertexCount(geometry, harness) == 3 * 8 * 9)
    }

    @Test("Without a profile it draws nothing and says why")
    func needsAProfile() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 64, renderHeight: 64) else { return }
        let sweep = try run(harness: harness) { _ in }
        #expect(sweep.outputGeometry.value == nil)
        if case .warning = sweep.status {} else { Issue.record("A missing profile is a warning, not \(String(describing: sweep.status))") }
    }
}
