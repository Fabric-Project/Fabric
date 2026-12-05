import Testing
import Foundation
import Metal
import simd
@testable import Fabric
import Satin

/// Platonic Solid, Prism and Cylinder Geometry, and polyhedra through Geometry Decompose and Compose.
@Suite("Polyhedron Geometry")
struct PolyhedronGeometryNodeTests
{
    @Test("Platonic Solid Geometry draws the shape chosen, flat or with one vertex per corner")
    func platonicSolid() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let node = PlatonicSolidGeometryNode(context: harness.context)
        #expect(node.inputShape.value == "Icosahedron")
        try harness.execute(node)
        let geometry = try #require(node.outputGeometry.value)
        #expect(geometry.indexCount == 20 * 3)

        node.inputShape.value = "Dodecahedron"
        node.inputFlatFaces.value = false
        try harness.execute(node)
        node.geometry.prepareVertexData()
        #expect(node.geometry.indexCount == 36 * 3)
        #expect(node.geometry.vertexCount == 20)
    }

    @Test("Prism Geometry's Kind and Sides change its faces")
    func prism() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let node = PrismGeometryNode(context: harness.context)
        try harness.execute(node)
        #expect(node.geometry.indexCount == (4 * 6 - 4) * 3, "a hexagonal prism")

        node.inputKind.value = "Bipyramid"
        node.inputSides.value = 5
        try harness.execute(node)
        node.geometry.prepareVertexData()
        #expect(node.geometry.indexCount == 10 * 3)
    }

    @Test("Cylinder Geometry outputs Satin's cylinder")
    func cylinder() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let node = CylinderGeometryNode(context: harness.context)
        try harness.execute(node)
        #expect(node.outputGeometry.value === node.geometry)
    }

    @Test("A polyhedron through Geometry Decompose and Geometry Compose draws the same vertices and indices, flat or not",
          arguments: [true, false])
    func roundTrip(flatFaces: Bool) throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 64, renderHeight: 64) else { return }
        let graph = Graph(context: harness.context)
        let solid = PlatonicSolidGeometryNode(context: harness.context)
        solid.inputShape.value = "Dodecahedron"
        solid.inputFlatFaces.value = flatFaces
        let decompose = GeometryDecomposeNode(context: harness.context)
        let compose = GeometryComposeNode(context: harness.context)
        compose.inputPrimitiveType.value = "Triangle"
        let material = BasicColorMaterialNode(context: harness.context)
        let mesh = MeshNode(context: harness.context)
        for node in [solid, decompose, compose, material, mesh] as [Node] { graph.addNode(node) }
        graph.connect(solid.outputGeometry, to: decompose.inputGeometry)
        graph.connect(decompose.outputPoints, to: compose.inputPoints)
        graph.connect(decompose.outputConnectivity, to: compose.inputConnectivity)
        graph.connect(compose.outputGeometry, to: mesh.inputGeometry)
        graph.connect(material.outputMaterial, to: mesh.inputMaterial)

        let renderer = harness.graphRenderer(for: graph)
        try renderer.startExecution()
        defer { try? renderer.stopExecution() }
        _ = try harness.execute(graph: graph, executionInfo: harness.makeExecutionInfo(), drawScene: true)

        #expect(decompose.deriveStatuses().isEmpty)
        #expect(compose.deriveStatuses().isEmpty)
        #expect(decompose.outputPoints.value?.count == (flatFaces ? 60 : 20), "flat: 12 pentagons of 5 corners; shared: 20 corners")
        #expect(compose.geometry.vertexCount == solid.geometry.vertexCount)
        #expect(compose.geometry.indexCount == solid.geometry.indexCount)

        let connectivity = try #require(decompose.outputConnectivity.value)
        let indices = Int.readStream(connectivity.attribute.buffer.contents(), layout: connectivity.attribute.layout, count: solid.geometry.indexCount)
        #expect(indices == ContiguousArray(solid.geometry.indexData.map { Int($0) }) )
    }
}
