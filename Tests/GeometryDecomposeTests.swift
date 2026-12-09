import Testing
import Foundation
import Metal
import simd
@testable import Fabric
import Satin

@Suite("Geometry Decompose and Compose")
struct GeometryDecomposeTests
{
    @Test("A box comes apart into its vertices' attributes and its indices")
    func boxComesApart() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 64, renderHeight: 64) else { return }
        let box = BoxGeometry(context: harness.context)
        let node = GeometryDecomposeNode(context: harness.context)
        node.inputGeometry.value = box
        try harness.execute(node)

        let points = try #require(node.outputPoints.value)
        #expect(points.attributes.map { $0.key } == [.position, .normal, .texcoord])
        #expect(points.count == box.vertexCount)
        let connectivity = try #require(node.outputConnectivity.value)
        #expect(connectivity.count == .known(box.indexCount))
        #expect(node.deriveStatuses().isEmpty)
    }

    @Test("Points drawn in order come back as themselves, with the indices 0, 1, 2 and so on")
    func pointsInOrderComeBack() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 64, renderHeight: 64) else { return }
        let points = try Satin.Points(positions: [[0, 0, 0], [1, 0, 0], [0, 1, 0], [1, 1, 0]], allocator: harness.context.gpuAllocator)
        let node = GeometryDecomposeNode(context: harness.context)
        node.inputGeometry.value = Geometry(context: harness.context, points: points, primitiveType: .point)
        try harness.execute(node)

        #expect(node.outputPoints.value?.position === points.position, "published attributes aren't copied")
        let connectivity = try #require(node.outputConnectivity.value)
        #expect(connectivity.count == .known(4))
        #expect(Int.readStream(connectivity.attribute.buffer.contents(), layout: connectivity.attribute.layout, count: 4) == [0, 1, 2, 3])
    }

    @Test("Tessellated geometry can't come apart, and says so")
    func tessellatedIsAnError() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 64, renderHeight: 64) else { return }
        let node = GeometryDecomposeNode(context: harness.context)
        node.inputGeometry.value = TessellationGeometry(baseGeometry: BoxGeometry(context: harness.context))
        try harness.execute(node)
        #expect(node.outputPoints.value == nil)
        #expect(node.deriveStatuses().count == 1)
    }

    @Test("A box through Geometry Decompose and Geometry Compose draws the same vertices and indices")
    func roundTripDrawsTheSame() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 64, renderHeight: 64) else { return }
        let graph = Graph(context: harness.context)
        let box = BoxGeometryNode(context: harness.context)
        let decompose = GeometryDecomposeNode(context: harness.context)
        let compose = GeometryComposeNode(context: harness.context)
        compose.inputPrimitiveType.value = "Triangle"
        let material = BasicColorMaterialNode(context: harness.context)
        let mesh = MeshNode(context: harness.context)
        for node in [box, decompose, compose, material, mesh] as [Node] { graph.addNode(node) }
        graph.connect(box.outputGeometry, to: decompose.inputGeometry)
        graph.connect(decompose.outputPoints, to: compose.inputPoints)
        graph.connect(decompose.outputConnectivity, to: compose.inputConnectivity)
        graph.connect(compose.outputGeometry, to: mesh.inputGeometry)
        graph.connect(material.outputMaterial, to: mesh.inputMaterial)

        let renderer = harness.graphRenderer(for: graph)
        try renderer.startExecution()
        defer { try? renderer.stopExecution() }
        _ = try harness.execute(graph: graph, executionInfo: harness.makeExecutionInfo(), drawScene: true)

        #expect(compose.deriveStatuses().isEmpty)
        #expect(compose.geometry.vertexCount == box.geometry.vertexCount)
        #expect(compose.geometry.indexCount == box.geometry.indexCount)
        #expect(compose.geometry.indexedDrawArguments == nil, "indices the CPU wrote draw as they are")
    }
}
