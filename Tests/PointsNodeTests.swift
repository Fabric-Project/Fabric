import Testing
import Foundation
import Metal
import simd
@testable import Fabric
import Satin

@Suite("Points nodes")
struct PointsNodeTests
{
    private func input<Value>(_ node: Node, _ name: String, as _: Value.Type) throws -> NodePort<Value>
    {
        try #require(node.findPort(named: name) as NodePort<Value>?)
    }

    private func stream<Element: GPUStreamElement>(_ values: ContiguousArray<Element>, _ harness: GraphExecutionTestHarness) throws -> GPUStream<Element>
    {
        try GPUStream(attribute: try Element.publishStream(values, allocator: harness.context.gpuAllocator).attribute)
    }

    @Test("Settings add each stream input in order, and the points carry the attributes wired to them")
    func settingsShapeTheInputsAndThePoints() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 64, renderHeight: 64) else { return }
        let node = ComposePointsNode(context: harness.context, settings: PointsSettings(
            hasNormals: false, hasColors: true, hasSizes: true, hasTexcoords: false, hasScales: false, hasRotations: false,
            customAttributes: [PointsCustomAttribute(name: "heat", components: 1)]))

        #expect(node.ports.map(\.name) == ["Positions", "Colors", "Sizes", "heat", "Points"])

        let positions = ContiguousArray<simd_float3>([[0, 0, 0], [1, 0, 0], [2, 0, 0], [3, 0, 0], [4, 0, 0]])
        node.inputPositions.value = try stream(positions, harness)
        try input(node, "inputColors", as: GPUStream<simd_float4>.self).value = try stream(ContiguousArray(repeating: simd_float4(1, 0, 0, 1), count: 5), harness)
        try input(node, "inputSizes", as: GPUStream<Float>.self).value = try stream(ContiguousArray<Float>(repeating: 2, count: 5), harness)
        try input(node, "inputCustom.heat.1", as: GPUStream<Float>.self).value = try stream(ContiguousArray<Float>(repeating: 0.5, count: 5), harness)
        try harness.execute(node)

        let points = try #require(node.outputPoints.value)
        #expect(points.count == 5)
        #expect(points.attributes.map { $0.key } == [.position, .color, .size, .previousPosition, .custom("heat")])
        #expect(AttributeBindings.bindings(for: points).map(\.index) == [.Position, .Color, .PointSize, .PreviousPosition, .Custom0])
    }

    @Test("Stroke Starts, a Bool stream, breaks the points into strokes, and Points Get Attribute reads it back")
    func strokeStartsBreakStrokes() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 64, renderHeight: 64) else { return }
        let compose = ComposePointsNode(context: harness.context, settings: PointsSettings(
            hasNormals: false, hasColors: false, hasSizes: false, hasTexcoords: false, hasScales: false, hasRotations: false,
            customAttributes: [], tracksMotion: false, hasPreviousPositions: false, hasStrokeStarts: true))
        #expect(compose.ports.map(\.name) == ["Positions", "Stroke Starts", "Points"])
        compose.inputPositions.value = try stream(ContiguousArray<simd_float3>([[0, 0, 0], [1, 0, 0], [5, 0, 0], [6, 0, 0]]), harness)
        try input(compose, "inputStrokeStarts", as: GPUStream<Bool>.self).value = try stream(ContiguousArray([true, false, true, false]), harness)
        try harness.execute(compose)

        let points = try #require(compose.outputPoints.value)
        #expect(points.attribute(.strokeStart)?.layout.scalar == .uint8)
        #expect(points.strokeRanges(closesAll: false)?.map(\.range) == [0 ..< 2, 2 ..< 4])

        let get = GetPointAttributeNode(context: harness.context, settings: PointAttributeSettings(
            attribute: .strokeStart, customAttribute: PointsCustomAttribute(name: "value", components: 1)))
        get.inputPoints.value = points
        try harness.execute(get)
        let starts = try #require(try input(get, "outputStream", as: GPUStream<Bool>.self).value)
        #expect(Bool.readStream(starts.attribute.buffer.contents(), layout: starts.attribute.layout, count: 4) == [true, false, true, false])
        #expect(get.deriveStatuses().isEmpty)
    }

    @Test("Turning an input off removes its port, and the others keep their ids")
    func removingAnInputKeepsTheOthers() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 64, renderHeight: 64) else { return }
        let node = ComposePointsNode(context: harness.context)
        node.setSettings(PointsSettings(hasNormals: false, hasColors: true, hasSizes: true, hasTexcoords: false, hasScales: false, hasRotations: false,
                                        customAttributes: []))
        let sizesID = try #require(node.findPort(named: "inputSizes") as Fabric.Port?).id

        node.setSettings(PointsSettings(hasNormals: false, hasColors: false, hasSizes: true, hasTexcoords: false, hasScales: false, hasRotations: false,
                                        customAttributes: []))
        #expect((node.findPort(named: "inputColors") as Fabric.Port?) == nil)
        #expect((node.findPort(named: "inputSizes") as Fabric.Port?)?.id == sizesID)
    }

    @Test("Unnamed and repeated custom attributes are dropped")
    func customAttributesAreNormalized() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 64, renderHeight: 64) else { return }
        let node = ComposePointsNode(context: harness.context, settings: PointsSettings(
            hasNormals: false, hasColors: false, hasSizes: false, hasTexcoords: false, hasScales: false, hasRotations: false,
            customAttributes: [PointsCustomAttribute(name: " ", components: 1),
                               PointsCustomAttribute(name: "a", components: 9),
                               PointsCustomAttribute(name: "a", components: 2)]))
        #expect((node.settings as? PointsSettings)?.customAttributes == [PointsCustomAttribute(name: "a", components: 4)])
    }

    @Test("Points with sizes draw bigger sprites through Geometry Compose")
    func sizedPointsDrawBigger() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 64, renderHeight: 64) else { return }

        func litPixelCount(sizes: ContiguousArray<Float>?) throws -> Int
        {
            let graph = Graph(context: harness.context)
            let points = ComposePointsNode(context: harness.context, settings: PointsSettings(
                hasNormals: false, hasColors: false, hasSizes: sizes != nil, hasTexcoords: false, hasScales: false, hasRotations: false, customAttributes: []))
            points.inputPositions.value = try stream(ContiguousArray<simd_float3>([[-0.5, 0, 0], [0.5, 0, 0]]), harness)
            if let sizes { try input(points, "inputSizes", as: GPUStream<Float>.self).value = try stream(sizes, harness) }
            let geometry = GeometryComposeNode(context: harness.context)
            let material = BasicColorMaterialNode(context: harness.context)
            let mesh = MeshNode(context: harness.context)
            for node in [points, geometry, material, mesh] as [Node] { graph.addNode(node) }
            graph.connect(points.outputPoints, to: geometry.inputPoints)
            graph.connect(geometry.outputGeometry, to: mesh.inputGeometry)
            graph.connect(material.outputMaterial, to: mesh.inputMaterial)

            let renderer = harness.graphRenderer(for: graph)
            try renderer.startExecution()
            defer { try? renderer.stopExecution() }
            let texture = try harness.execute(graph: graph, executionInfo: harness.makeExecutionInfo(), drawScene: true)
            return try litPixels(of: texture, harness)
        }

        let unsized = try litPixelCount(sizes: nil)
        let sized = try litPixelCount(sizes: [8, 8])
        #expect(unsized > 0, "points draw without sizes")
        #expect(sized > unsized * 4, "sizes enlarge each point")
    }

    @Test("Connectivity draws the points by index with its own count; unwired draws them in order, wired and empty draws nothing")
    func connectivityIndexesThePoints() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 64, renderHeight: 64) else { return }

        // Six points (a square of two triangles), drawn through Geometry Compose into a mesh.
        func drawn(_ indices: ContiguousArray<Int>?, primitive: String = "Triangle", gpuWritten: Bool = false) throws -> GeometryComposeNode
        {
            let graph = Graph(context: harness.context)
            let points = IterationPointsNode(context: harness.context)
            let geometry = GeometryComposeNode(context: harness.context)
            geometry.inputPrimitiveType.value = primitive
            let material = BasicColorMaterialNode(context: harness.context)
            let mesh = MeshNode(context: harness.context)
            for node in [points, geometry, material, mesh] as [Node] { graph.addNode(node) }
            graph.connect(points.outputPoints, to: geometry.inputPoints)
            graph.connect(geometry.outputGeometry, to: mesh.inputGeometry)
            graph.connect(material.outputMaterial, to: mesh.inputMaterial)
            if let indices
            {
                let connectivity = IndexStreamTestNode(context: harness.context)
                connectivity.values = indices
                connectivity.gpuWritten = gpuWritten
                graph.addNode(connectivity)
                graph.connect(connectivity.outputIndices, to: geometry.inputConnectivity)
            }

            let renderer = harness.graphRenderer(for: graph)
            try renderer.startExecution()
            defer { try? renderer.stopExecution() }
            _ = try harness.execute(graph: graph, executionInfo: harness.makeExecutionInfo(), drawScene: true)
            return geometry
        }

        let inOrder = try drawn(nil)
        #expect(inOrder.geometry.elementBuffer == nil)
        #expect(!inOrder.geometry.drawsNothing)

        let firstTriangle = try drawn([0, 1, 2])
        #expect(firstTriangle.geometry.indexCount == 3)
        #expect(firstTriangle.deriveStatuses().isEmpty)

        #expect(try drawn([]).geometry.drawsNothing)

        let pastTheEnd = try drawn([0, 1, 6])
        #expect(pastTheEnd.deriveStatuses().count == 1)
        #expect(try drawn([0, -1, 1]).deriveStatuses().count == 1, "-1 restarts strips, and only strips")
        #expect(try drawn([0, 1, -1, 2, 3], primitive: "Line Strip").deriveStatuses().isEmpty)

        // Indices a GPU pass wrote are packed, checked and counted on the GPU, so the geometry draws
        // by the arguments it wrote; one past the end draws nothing there, with no status to show.
        let gpuIndexed = try drawn([0, 1, 2], gpuWritten: true)
        #expect(gpuIndexed.geometry.indexedDrawArguments != nil)
        #expect(gpuIndexed.geometry.indexCount == 3)
        #expect(gpuIndexed.deriveStatuses().isEmpty)
        #expect(try drawn([0, 1, 6], gpuWritten: true).geometry.indexedDrawArguments != nil)
    }

    @Test("Connectivity that hasn't changed isn't checked again when only the points change", arguments: [false, true])
    func unchangedConnectivityIsReused(gpuWritten: Bool) throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 64, renderHeight: 64) else { return }
        let graph = Graph(context: harness.context)
        // New points every frame, as an animation makes; the same indices throughout.
        let points = IterationPointsNode(context: harness.context)
        let connectivity = IndexStreamTestNode(context: harness.context)
        connectivity.values = [0, 1, 2, 3, 4, 5]
        connectivity.gpuWritten = gpuWritten
        connectivity.publishesOnce = true
        let geometry = GeometryComposeNode(context: harness.context)
        geometry.inputPrimitiveType.value = "Triangle"
        let material = BasicColorMaterialNode(context: harness.context)
        let mesh = MeshNode(context: harness.context)
        for node in [points, connectivity, geometry, material, mesh] as [Node] { graph.addNode(node) }
        graph.connect(points.outputPoints, to: geometry.inputPoints)
        graph.connect(connectivity.outputIndices, to: geometry.inputConnectivity)
        graph.connect(geometry.outputGeometry, to: mesh.inputGeometry)
        graph.connect(material.outputMaterial, to: mesh.inputMaterial)

        let renderer = harness.graphRenderer(for: graph)
        try renderer.startExecution()
        defer { try? renderer.stopExecution() }
        _ = try harness.execute(graph: graph, executionInfo: harness.makeExecutionInfo(frameNumber: 0), drawScene: true)
        let firstIndices = try #require(geometry.geometry.elementBuffer)
        let firstPoints = points.publishCount

        _ = try harness.execute(graph: graph, executionInfo: harness.makeExecutionInfo(frameNumber: 1), drawScene: true)
        #expect(points.publishCount > firstPoints, "the points changed")
        #expect(geometry.geometry.elementBuffer === firstIndices, "the checked indices were kept")
        #expect(geometry.deriveStatuses().isEmpty)
    }

    private func litPixels(of texture: MTLTexture, _ harness: GraphExecutionTestHarness) throws -> Int
    {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: texture.pixelFormat, width: texture.width,
                                                                  height: texture.height, mipmapped: false)
        descriptor.storageMode = .shared
        guard let readback = harness.context.device.makeTexture(descriptor: descriptor),
              let commandBuffer = harness.renderer.commandQueue.makeCommandBuffer(),
              let blit = commandBuffer.makeBlitCommandEncoder()
        else { throw GraphExecutionTestFailure("Failed to make the readback texture") }
        blit.copy(from: texture, to: readback)
        blit.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        var bytes = [UInt8](repeating: 0, count: texture.width * texture.height * 4)
        bytes.withUnsafeMutableBytes { buffer in
            if let baseAddress = buffer.baseAddress
            {
                readback.getBytes(baseAddress, bytesPerRow: texture.width * 4,
                                  from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
            }
        }
        // Lit: any pixel unlike the top-left corner, which is background whatever the clear colour.
        let background = Array(bytes[0 ..< 4])
        return stride(from: 0, to: bytes.count, by: 4).filter { Array(bytes[$0 ..< $0 + 4]) != background }.count
    }
}
