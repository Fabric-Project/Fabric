import Metal
import simd
@testable import Fabric
import Satin

/// A test-only points producer, and a graph helper that draws its points through Geometry Compose.

/// Publishes a square of two triangles at x = `offsets[iteration]`, or at `fixedOffset` when set:
/// new points on every execution, or only on the first when `publishesOnce`, as a static input would.
final class IterationPointsNode: Node
{
    override class var name: String { "Iteration Points" }
    override class var nodeType: Node.NodeType { .Utility }
    override class var nodeExecutionMode: Node.ExecutionMode { .Provider }
    override class var nodeTimeMode: Node.TimeMode { .None }
    override class var nodeDescription: String { "Publishes an iteration-placed square as points" }

    var offsets: [Float] = [0]
    var fixedOffset: Float?
    var halfSize: Float = 0.15
    var publishesOnce = false
    private(set) var publishCount = 0

    var outputPoints: NodePort<Satin.Points> { port(named: "outputPoints") }

    override class func registerPorts(context: Context) -> [(name: String, port: Fabric.Port)]
    {
        super.registerPorts(context: context) + [
            ("outputPoints", NodePort<Satin.Points>(name: "Points", kind: .Outlet)),
        ]
    }

    override func execute(renderer: GraphRenderer, executionInfo: GraphExecutionInfo,
                          renderPassDescriptor: MTLRenderPassDescriptor, commandBuffer: MTLCommandBuffer) throws
    {
        if publishesOnce, publishCount > 0 { return }
        let iteration = executionInfo.iterationInfo?.currentIteration ?? 0
        let x = fixedOffset ?? offsets[min(iteration, offsets.count - 1)]
        let size = halfSize
        let square: ContiguousArray<simd_float3> = [
            [x - size, -size, 0], [x + size, -size, 0], [x + size, size, 0],
            [x - size, -size, 0], [x + size, size, 0], [x - size, size, 0],
        ]
        outputPoints.send(try Satin.Points(positions: square, allocator: context.gpuAllocator), force: true)
        publishCount += 1
    }
}

/// Publishes `values` as an Int stream on every execution, as a Connectivity producer would: as
/// the CPU wrote them, or, with `gpuWritten`, as if a GPU pass had.
final class IndexStreamTestNode: Node
{
    override class var name: String { "Index Stream" }
    override class var nodeType: Node.NodeType { .Utility }
    override class var nodeExecutionMode: Node.ExecutionMode { .Provider }
    override class var nodeTimeMode: Node.TimeMode { .None }
    override class var nodeDescription: String { "Publishes a fixed list of indices as a stream" }

    var values: ContiguousArray<Int> = []
    var gpuWritten = false
    /// Publishes only on the first execution, as a static input would.
    var publishesOnce = false
    private var hasPublished = false

    var outputIndices: NodePort<GPUStream<Int>> { port(named: "outputIndices") }

    override class func registerPorts(context: Context) -> [(name: String, port: Fabric.Port)]
    {
        super.registerPorts(context: context) + [
            ("outputIndices", NodePort<GPUStream<Int>>(name: "Indices", kind: .Outlet)),
        ]
    }

    override func execute(renderer: GraphRenderer, executionInfo: GraphExecutionInfo,
                          renderPassDescriptor: MTLRenderPassDescriptor, commandBuffer: MTLCommandBuffer) throws
    {
        if publishesOnce, hasPublished { return }
        hasPublished = true
        var attribute = try Int.publishStream(values, allocator: context.gpuAllocator).attribute
        if gpuWritten
        {
            attribute = PublishedAttribute(adopting: attribute.buffer, layout: attribute.layout, count: attribute.count)
        }
        outputIndices.send(try GPUStream(attribute: attribute, count: .known(values.count)), force: true)
    }
}

/// Points → triangles → mesh with a basic colour material, in `graph`. Returns the producer.
@discardableResult
func addPointsMesh(to graph: Graph, context: Context, offsets: [Float], fixedOffset: Float? = nil, publishesOnce: Bool = false) -> IterationPointsNode
{
    let points = IterationPointsNode(context: context)
    points.offsets = offsets
    points.fixedOffset = fixedOffset
    points.publishesOnce = publishesOnce
    let triangles = GeometryComposeNode(context: context)
    triangles.inputPrimitiveType.value = "Triangle"
    let material = BasicColorMaterialNode(context: context)
    let mesh = MeshNode(context: context)
    mesh.inputCullingMode.value = "None"
    for node in [points, triangles, material, mesh] as [Node] { graph.addNode(node) }
    graph.connect(points.outputPoints, to: triangles.inputPoints)
    graph.connect(triangles.outputGeometry, to: mesh.inputGeometry)
    graph.connect(material.outputMaterial, to: mesh.inputMaterial)
    return points
}
