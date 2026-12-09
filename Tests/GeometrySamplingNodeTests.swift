import Testing
import Combine
import Foundation
import Metal
import simd
@testable import Fabric
import Satin

/// Stream Inside Geometry and Points on Geometry: streams and points from a mesh's triangles, read on the GPU.
@Suite("Geometry sampling nodes", .serialized)
struct GeometrySamplingNodeTests
{
    /// Pulls on up to four outputs, so the nodes feeding it execute.
    private final class Pull: Node
    {
        override class var name: String { "Pull" }
        override class var nodeType: Node.NodeType { .Debug }
        override class var nodeExecutionMode: Node.ExecutionMode { .Consumer }
        override class var nodeTimeMode: Node.TimeMode { .None }
        override class var nodeDescription: String { "Pulls values for tests" }
        override class func registerPorts(context: Context) -> [(name: String, port: Fabric.Port)]
        {
            super.registerPorts(context: context) + (0..<4).map { ("input\($0)", NodePort<PortValue>(name: "Value \($0)", kind: .Inlet)) }
        }
        func input(_ index: Int) -> NodePort<PortValue> { port(named: "input\(index)") }
        override func execute(renderer: GraphRenderer, executionInfo: GraphExecutionInfo,
                              renderPassDescriptor: MTLRenderPassDescriptor, commandBuffer: MTLCommandBuffer) throws {}
    }

    private func run(_ graph: Graph, _ harness: GraphExecutionTestHarness) throws
    {
        let renderer = harness.graphRenderer(for: graph)
        try renderer.startExecution()
        defer { try? renderer.stopExecution() }
        let commands = try #require(renderer.makeCommandBuffer())
        try renderer.execute(graph: graph, executionInfo: harness.makeExecutionInfo(), renderPassDescriptor: MTLRenderPassDescriptor(), commandBuffer: commands)
        commands.commit()
        commands.waitUntilCompleted()
        #expect(commands.status == .completed)
    }

    /// `count` elements of `components` floats (or ints) from a GPU-only attribute.
    private func read<T>(_ attribute: PublishedAttribute, as: T.Type, harness: GraphExecutionTestHarness) throws -> [T]
    {
        let device = harness.context.device
        let length = attribute.count * attribute.layout.byteStride
        let shared = try #require(device.makeBuffer(length: max(length, 4), options: .storageModeShared))
        let queue = try #require(device.makeCommandQueue())
        let commands = try #require(queue.makeCommandBuffer())
        let blit = try #require(commands.makeBlitCommandEncoder())
        blit.copy(from: attribute.buffer, sourceOffset: attribute.layout.byteOffset, to: shared, destinationOffset: 0, size: length)
        blit.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        let stride = attribute.layout.byteStride
        return (0..<attribute.count).map { (shared.contents() + $0 * stride).loadUnaligned(as: T.self) }
    }

    private func positionsStream(_ positions: [simd_float3], _ harness: GraphExecutionTestHarness) throws -> GPUStream<simd_float3>
    {
        try GPUStream(attribute: try simd_float3.publishStream(ContiguousArray(positions), allocator: harness.context.gpuAllocator).attribute)
    }

    /// A box 2 units across, centered on the origin: Satin's own interleaved, indexed geometry.
    private func box(_ harness: GraphExecutionTestHarness) -> Geometry
    {
        BoxGeometry(context: harness.context, size: 2)
    }

    /// Runs Stream Inside Geometry and returns its weight, inside and distance per position.
    private func inside(_ positions: [simd_float3], geometry: Geometry, transform: simd_float4x4? = nil, softness: Float = 0,
                        harness: GraphExecutionTestHarness) throws -> (weight: [Float], inside: [Bool], distance: [Float])
    {
        let graph = Graph(context: harness.context)
        let node = InsideGeometryNode(context: harness.context)
        node.inputPositions.value = try positionsStream(positions, harness)
        node.inputGeometry.value = geometry
        if let transform { node.inputTransform.value = transform }
        node.inputSoftness.value = softness
        let pull = Pull(context: harness.context)
        graph.addNode(node)
        graph.addNode(pull)
        graph.connect(node.outputWeight, to: pull.input(0))
        graph.connect(node.outputDistance, to: pull.input(1))
        try run(graph, harness)
        #expect(node.status == nil, "\(String(describing: node.status))")
        let weight = try read(try #require(node.outputWeight.value).attribute, as: Float.self, harness: harness)
        let inside = try read(try #require(node.outputInside.value).attribute, as: Bool.self, harness: harness)
        let distance = try read(try #require(node.outputDistance.value).attribute, as: Float.self, harness: harness)
        return (weight, inside, distance)
    }

    // MARK: Stream Inside Geometry

    @Test("Points inside a box are 1, outside 0, with signed distance")
    func insideBox() throws
    {
        guard let harness = GraphExecutionTestHarness() else { return }
        let result = try inside([[0, 0, 0], [0.5, 0.5, 0.5], [2, 0, 0], [0, 1.5, 0]], geometry: box(harness), harness: harness)
        #expect(result.weight == [1, 1, 0, 0])
        #expect(result.inside == [true, true, false, false])
        #expect(abs(result.distance[0] + 1) < 1e-4)
        #expect(abs(result.distance[1] + 0.5) < 1e-4)
        #expect(abs(result.distance[2] - 1) < 1e-4)
        #expect(abs(result.distance[3] - 0.5) < 1e-4)
    }

    @Test("Transform places the mesh among the positions")
    func insideTransformed() throws
    {
        guard let harness = GraphExecutionTestHarness() else { return }
        let moved = simd_float4x4(columns: ([1, 0, 0, 0], [0, 1, 0, 0], [0, 0, 1, 0], [5, 0, 0, 1]))
        let result = try inside([[5, 0, 0], [0, 0, 0]], geometry: box(harness), transform: moved, harness: harness)
        #expect(result.weight == [1, 0])
    }

    @Test("Softness fades Weight across the surface, and Inside ignores it")
    func insideSoft() throws
    {
        guard let harness = GraphExecutionTestHarness() else { return }
        let result = try inside([[0, 0, 0], [0.999, 0, 0], [1.001, 0, 0], [3, 0, 0]], geometry: box(harness), softness: 0.5, harness: harness)
        #expect(result.weight[0] == 1)
        #expect(abs(result.weight[1] - 0.5) < 0.02)
        #expect(abs(result.weight[2] - 0.5) < 0.02)
        #expect(result.weight[3] == 0)
        // Inside ignores Softness: only the surface decides it.
        #expect(result.inside == [true, true, false, false])
    }

    /// A tetrahedron made from published Points, as a GPU pipeline would hand it over, with its
    /// triangles wound either way: inside doesn't depend on the order.
    @Test("Published points geometry, either winding", arguments: [false, true])
    func insidePublishedTetrahedron(reversed: Bool) throws
    {
        guard let harness = GraphExecutionTestHarness() else { return }
        let corners: [simd_float3] = [[1, 1, 1], [1, -1, -1], [-1, 1, -1], [-1, -1, 1]]
        var faces: [(Int, Int, Int)] = [(0, 1, 2), (0, 3, 1), (0, 2, 3), (1, 3, 2)]
        if reversed { faces = faces.map { ($0.0, $0.2, $0.1) } }
        let soup = ContiguousArray(faces.flatMap { [corners[$0.0], corners[$0.1], corners[$0.2]] })
        let geometry = Geometry(context: harness.context, points: try Satin.Points(positions: soup, allocator: harness.context.gpuAllocator),
                                primitiveType: .triangle)
        let result = try inside([[0, 0, 0], [3, 3, 3]], geometry: geometry, harness: harness)
        #expect(result.weight == [1, 0])
    }

    @Test("A geometry that isn't triangles reports it and outputs nothing")
    func insideNotTriangles() throws
    {
        guard let harness = GraphExecutionTestHarness() else { return }
        let graph = Graph(context: harness.context)
        let node = InsideGeometryNode(context: harness.context)
        node.inputPositions.value = try positionsStream([[0, 0, 0]], harness)
        let points = Geometry(context: harness.context, points: try Satin.Points(positions: [[0, 0, 0]], allocator: harness.context.gpuAllocator),
                              primitiveType: .point)
        node.inputGeometry.value = points
        let pull = Pull(context: harness.context)
        graph.addNode(node)
        graph.addNode(pull)
        graph.connect(node.outputWeight, to: pull.input(0))
        try run(graph, harness)
        #expect(node.status != nil)
        #expect(node.outputWeight.value == nil)
    }

    @Test("A mesh with no triangles masks every position outside, at any Softness")
    func insideEmptyMesh() throws
    {
        guard let harness = GraphExecutionTestHarness() else { return }
        let empty = Geometry(context: harness.context, points: try Satin.Points(positions: [], allocator: harness.context.gpuAllocator),
                             primitiveType: .triangle)
        for softness: Float in [0, 0.5]
        {
            let result = try inside([[0, 0, 0], [3, 0, 0]], geometry: empty, softness: softness, harness: harness)
            #expect(result.weight == [0, 0])
            #expect(result.inside == [false, false])
            #expect(result.distance.allSatisfy { $0 == .infinity })
        }
    }

    @Test("Connecting a geometry that can't be sampled, and then one that can, updates the node's status",
          arguments: [false, true])
    func samplingFailureRefreshesStatus(scatters: Bool) throws
    {
        guard let harness = GraphExecutionTestHarness() else { return }
        let graph = Graph(context: harness.context)
        let pull = Pull(context: harness.context)
        graph.addNode(pull)
        let node: Node
        let geometryInlet: NodePort<Geometry>
        if scatters
        {
            let scatter = PointsOnGeometryNode(context: harness.context)
            graph.addNode(scatter)
            graph.connect(scatter.outputPoints, to: pull.input(0))
            node = scatter
            geometryInlet = scatter.inputGeometry
        }
        else
        {
            let inside = InsideGeometryNode(context: harness.context)
            inside.inputPositions.value = try positionsStream([[0, 0, 0]], harness)
            graph.addNode(inside)
            graph.connect(inside.outputWeight, to: pull.input(0))
            node = inside
            geometryInlet = inside.inputGeometry
        }

        var notifications = 0
        let subscription = node.subtitleSubject.sink { notifications += 1 }
        defer { subscription.cancel() }

        geometryInlet.value = Geometry(context: harness.context,
                                       points: try Satin.Points(positions: [[0, 0, 0]], allocator: harness.context.gpuAllocator),
                                       primitiveType: .point)
        try run(graph, harness)
        #expect(node.status != nil)
        let afterFailure = notifications
        #expect(afterFailure > 0)

        geometryInlet.value = box(harness)
        try run(graph, harness)
        #expect(node.status == nil)
        #expect(notifications > afterFailure)
    }

    // MARK: Points on Geometry

    private func scatter(geometry: Geometry, count: Int, seed: Int, harness: GraphExecutionTestHarness) throws -> PointsOnGeometryNode
    {
        let graph = Graph(context: harness.context)
        let node = PointsOnGeometryNode(context: harness.context)
        node.inputGeometry.value = geometry
        node.inputCount.value = count
        node.inputSeed.value = seed
        let pull = Pull(context: harness.context)
        graph.addNode(node)
        graph.addNode(pull)
        graph.connect(node.outputPoints, to: pull.input(0))
        graph.connect(node.outputPositions, to: pull.input(1))
        graph.connect(node.outputNormals, to: pull.input(2))
        graph.connect(node.outputTriangleIndices, to: pull.input(3))
        try run(graph, harness)
        #expect(node.status == nil, "\(String(describing: node.status))")
        return node
    }

    @Test("Points land on the box's surface, with its face normals")
    func scatterOnBox() throws
    {
        guard let harness = GraphExecutionTestHarness() else { return }
        let node = try scatter(geometry: box(harness), count: 4000, seed: 7, harness: harness)
        let positions = try read(try #require(node.outputPositions.value).attribute, as: simd_float4.self, harness: harness)
        let normals = try read(try #require(node.outputNormals.value).attribute, as: simd_float4.self, harness: harness)
        let triangles = try read(try #require(node.outputTriangleIndices.value).attribute, as: Int32.self, harness: harness)
        #expect(positions.count == 4000)
        #expect(node.outputPoints.value?.count == 4000)

        var perFace = [Int](repeating: 0, count: 6)
        for (position, normal) in zip(positions, normals)
        {
            let p = simd_make_float3(position)
            // On the surface: its largest coordinate is on a face.
            #expect(abs(simd_reduce_max(simd_abs(p)) - 1) < 1e-4)
            // The normal is the face's: a unit axis pointing out through the point.
            let n = simd_make_float3(normal)
            #expect(abs(simd_length(n) - 1) < 1e-4)
            let axis = (0..<3).max { abs(p[$0]) < abs(p[$1]) }!
            #expect(abs(abs(n[axis]) - 1) < 1e-3)
            perFace[axis * 2 + (p[axis] > 0 ? 1 : 0)] += 1
        }
        // Even by area: every face gets about a sixth (expected ~667 each).
        #expect(perFace.allSatisfy { $0 > 500 && $0 < 850 }, "\(perFace)")
        #expect(triangles.allSatisfy { $0 >= 0 && $0 < 12 })
    }

    /// 10,800 triangles: the area running total takes two scan levels (1,024 per block).
    @Test("A fine mesh scans across blocks and stays even")
    func scatterFineMesh() throws
    {
        guard let harness = GraphExecutionTestHarness() else { return }
        let fine = BoxGeometry(context: harness.context, size: 2, resolution: 30)
        let node = try scatter(geometry: fine, count: 12_000, seed: 11, harness: harness)
        let positions = try read(try #require(node.outputPositions.value).attribute, as: simd_float4.self, harness: harness)
        var perFace = [Int](repeating: 0, count: 6)
        for position in positions
        {
            let p = simd_make_float3(position)
            #expect(abs(simd_reduce_max(simd_abs(p)) - 1) < 1e-4)
            let axis = (0..<3).max { abs(p[$0]) < abs(p[$1]) }!
            perFace[axis * 2 + (p[axis] > 0 ? 1 : 0)] += 1
        }
        // ~2,000 each; a broken carry between blocks would starve or flood whole faces.
        #expect(perFace.allSatisfy { $0 > 1_800 && $0 < 2_200 }, "\(perFace)")
    }

    @Test("The same seed gives the same points; another gives others")
    func scatterSeeds() throws
    {
        guard let harness = GraphExecutionTestHarness() else { return }
        let first = try read(try #require(scatter(geometry: box(harness), count: 64, seed: 1, harness: harness).outputPositions.value).attribute,
                             as: simd_float4.self, harness: harness)
        let again = try read(try #require(scatter(geometry: box(harness), count: 64, seed: 1, harness: harness).outputPositions.value).attribute,
                             as: simd_float4.self, harness: harness)
        let other = try read(try #require(scatter(geometry: box(harness), count: 64, seed: 2, harness: harness).outputPositions.value).attribute,
                             as: simd_float4.self, harness: harness)
        #expect(first == again)
        #expect(first != other)
    }

    /// Points whose count a GPU pass wrote: only the live triangles are scattered over. Capacity
    /// holds two triangles; the count says one is live.
    @Test("A GPU-written count limits the triangles")
    func scatterGPUCount() throws
    {
        guard let harness = GraphExecutionTestHarness() else { return }
        let device = harness.context.device
        let soup = ContiguousArray<simd_float3>([[0, 0, 0], [1, 0, 0], [0, 1, 0], [10, 10, 10], [11, 10, 10], [10, 11, 10]])
        let position = try PublishedAttribute.publishing(soup, scalar: .float32, components: 3, allocator: harness.context.gpuAllocator)
        var arguments = MTLDrawPrimitivesIndirectArguments(vertexCount: 3, instanceCount: 1, vertexStart: 0, baseInstance: 0)
        let argumentsBuffer = try #require(device.makeBuffer(bytes: &arguments, length: MemoryLayout<MTLDrawPrimitivesIndirectArguments>.stride,
                                                             options: .storageModeShared))
        let points = try Satin.Points(attributes: [(.position, position)], bounds: nil,
                                      drawArguments: try DrawArguments(buffer: argumentsBuffer, offset: 0))
        let geometry = Geometry(context: harness.context, points: points, primitiveType: .triangle)

        let node = try scatter(geometry: geometry, count: 200, seed: 3, harness: harness)
        let triangles = try read(try #require(node.outputTriangleIndices.value).attribute, as: Int32.self, harness: harness)
        let positions = try read(try #require(node.outputPositions.value).attribute, as: simd_float4.self, harness: harness)
        #expect(triangles.allSatisfy { $0 == 0 })
        #expect(positions.allSatisfy { simd_reduce_max(simd_make_float3($0)) <= 1 + 1e-5 })
    }

    // MARK: Posed pieces

    /// A box as one piece, as text split into pieces or a cutting node's output would be.
    private func boxWithPieces(_ harness: GraphExecutionTestHarness) throws -> Geometry
    {
        let box = BoxGeometry(context: harness.context, size: 2)
        box.update()
        box.setPieces(try GeometryPieces(parentIndices: [-1], centers: [.zero], sizes: [8], sizeMeasure: .volume,
                                         vertexRanges: [0..<box.vertexCount]))
        return box
    }

    private func translation(_ x: Float) -> simd_float4x4
    {
        simd_float4x4(columns: ([1, 0, 0, 0], [0, 1, 0, 0], [0, 0, 1, 0], [x, 0, 0, 1]))
    }

    /// Runs `frames` frames of `graph` on one renderer, calling `between` before each frame after the first.
    private func runFrames(_ graph: Graph, _ harness: GraphExecutionTestHarness, frames: Int, between: (Int) throws -> Void) throws
    {
        let renderer = harness.graphRenderer(for: graph)
        try renderer.startExecution()
        defer { try? renderer.stopExecution() }
        for frame in 0..<frames
        {
            if frame > 0 { try between(frame) }
            let commands = try #require(renderer.makeCommandBuffer())
            try renderer.execute(graph: graph, executionInfo: harness.makeExecutionInfo(frameNumber: frame),
                                 renderPassDescriptor: MTLRenderPassDescriptor(), commandBuffer: commands)
            commands.commit()
            commands.waitUntilCompleted()
            #expect(commands.status == .completed)
        }
    }

    /// Transform Pieces' output reads posed, as it draws, and follows a new pose though the same
    /// geometry object comes through.
    @Test("A polyhedron with shared corners reads as any indexed geometry: inside it, and points on its faces")
    func polyhedronInsideAndScatter() throws
    {
        guard let harness = GraphExecutionTestHarness() else { return }
        let octahedron = PolyhedronGeometry(context: harness.context, shape: .octahedron, radius: 1, flatFaces: false)
        let result = try inside([[0, 0, 0], [0.2, 0.2, 0.2], [0.6, 0.6, 0], [2, 0, 0]], geometry: octahedron, harness: harness)
        #expect(result.weight == [1, 1, 0, 0])

        let node = try scatter(geometry: octahedron, count: 500, seed: 3, harness: harness)
        let positions = try read(try #require(node.outputPositions.value).attribute, as: simd_float4.self, harness: harness)
        #expect(positions.count == 500)
        // On an octahedron of radius 1, |x| + |y| + |z| = 1.
        #expect(positions.allSatisfy { abs(simd_reduce_add(simd_abs(simd_make_float3($0))) - 1) < 1e-4 })
    }

    @Test("Points on Geometry follows Transform Pieces' pose")
    func scatterPosedPieces() throws
    {
        guard let harness = GraphExecutionTestHarness() else { return }
        let graph = Graph(context: harness.context)
        let pieces = TransformPiecesNode(context: harness.context)
        pieces.inputGeometry.value = try boxWithPieces(harness)
        pieces.inputTransforms.value = [translation(5)]
        let node = PointsOnGeometryNode(context: harness.context)
        node.inputCount.value = 500
        let pull = Pull(context: harness.context)
        for n in [pieces, node, pull] as [Node] { graph.addNode(n) }
        graph.connect(pieces.outputGeometry, to: node.inputGeometry)
        graph.connect(node.outputPositions, to: pull.input(0))

        var centers: [Float] = []
        try runFrames(graph, harness, frames: 2) { _ in
            centers.append(try self.meanX(node, harness))
            pieces.inputTransforms.value = [self.translation(10)]
        }
        centers.append(try meanX(node, harness))
        #expect(node.status == nil, "\(String(describing: node.status))")

        // The box spans x from -1 to 1 at rest, so its points average about its offset.
        #expect(abs(centers[0] - 5) < 0.2, "\(centers)")
        #expect(abs(centers[1] - 10) < 0.2, "\(centers)")
    }

    private func meanX(_ node: PointsOnGeometryNode, _ harness: GraphExecutionTestHarness) throws -> Float
    {
        let positions = try read(try #require(node.outputPositions.value).attribute, as: simd_float4.self, harness: harness)
        for p in positions { #expect(abs(simd_reduce_max(simd_abs(simd_make_float3(p) - [simd_reduce_max(simd_make_float3(p)) > 7 ? 10 : 5, 0, 0])) - 1) < 1e-3) }
        return positions.map(\.x).reduce(0, +) / Float(positions.count)
    }

    @Test("Stream Inside Geometry tests against Transform Pieces' pose")
    func insidePosedPieces() throws
    {
        guard let harness = GraphExecutionTestHarness() else { return }
        let graph = Graph(context: harness.context)
        let pieces = TransformPiecesNode(context: harness.context)
        pieces.inputGeometry.value = try boxWithPieces(harness)
        pieces.inputTransforms.value = [translation(5)]
        let node = InsideGeometryNode(context: harness.context)
        node.inputPositions.value = try positionsStream([[0, 0, 0], [5, 0, 0], [10, 0, 0]], harness)
        let pull = Pull(context: harness.context)
        for n in [pieces, node, pull] as [Node] { graph.addNode(n) }
        graph.connect(pieces.outputGeometry, to: node.inputGeometry)
        graph.connect(node.outputWeight, to: pull.input(0))

        var masks: [[Float]] = []
        try runFrames(graph, harness, frames: 2) { _ in
            masks.append(try self.read(try #require(node.outputWeight.value).attribute, as: Float.self, harness: harness))
            pieces.inputTransforms.value = [self.translation(10)]
        }
        masks.append(try read(try #require(node.outputWeight.value).attribute, as: Float.self, harness: harness))
        #expect(masks[0] == [0, 1, 0], "\(masks)")
        #expect(masks[1] == [0, 0, 1], "\(masks)")
    }
}
