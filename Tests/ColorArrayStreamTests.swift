import Testing
import Foundation
import Metal
import simd
@testable import Fabric
import Satin

@Suite("Color arrays into streams", .serialized)
struct ColorArrayStreamTests
{
    private final class PointsConsumer: Node
    {
        override class var name: String { "Points Consumer" }
        override class var nodeType: Node.NodeType { .Utility }
        override class var nodeExecutionMode: Node.ExecutionMode { .Consumer }
        override class var nodeTimeMode: Node.TimeMode { .None }
        override class var nodeDescription: String { "Records points for tests" }
        override class func registerPorts(context: Context) -> [(name: String, port: Fabric.Port)]
        {
            super.registerPorts(context: context) + [("input", NodePort<Satin.Points>(name: "Points", kind: .Inlet))]
        }
        var input: NodePort<Satin.Points> { port(named: "input") }
        var recorded: [Satin.Points?] = []
        override func execute(renderer: GraphRenderer, executionInfo: GraphExecutionInfo,
                              renderPassDescriptor: MTLRenderPassDescriptor, commandBuffer: MTLCommandBuffer) throws
        {
            recorded.append(input.value)
        }
    }

    private func runFrames(_ graph: Graph, _ harness: GraphExecutionTestHarness, frames: Int) throws
    {
        let renderer = harness.graphRenderer(for: graph)
        try renderer.startExecution()
        defer { try? renderer.stopExecution() }
        for frame in 0..<frames
        {
            let commands = try #require(renderer.makeCommandBuffer())
            try renderer.execute(graph: graph, executionInfo: harness.makeExecutionInfo(frameNumber: frame),
                                 renderPassDescriptor: MTLRenderPassDescriptor(), commandBuffer: commands)
            commands.commit()
            commands.waitUntilCompleted()
        }
    }

    private func run(rangeType: PortType) throws -> [Satin.Points?]
    {
        let harness = try #require(GraphExecutionTestHarness())
        let context = harness.context
        let graph = Graph(context: context)

        let fromColor = ColorPassThroughNode(context: context)
        let toColor = ColorPassThroughNode(context: context)
        let range = ArrayRangeInterpolateNode(context: context, portType: rangeType)
        let colorStream = ArrayToStreamNode(context: context, strategy: PortType.Vector4)
        let positionRange = ArrayRangeInterpolateNode(context: context, portType: .Vector3)
        let positionStream = ArrayToStreamNode(context: context, strategy: PortType.Vector3)
        let points = ComposePointsNode(context: context, settings: PointsSettings(hasNormals: false, hasColors: true, hasSizes: false,
                                                                           hasTexcoords: false, hasScales: false, hasRotations: false, hasStrips: false, customAttributes: []))
        let consumer = PointsConsumer(context: context)
        for node in [fromColor, toColor, range, colorStream, positionRange, positionStream, points, consumer] as [Node]
        {
            graph.addNode(node)
        }

        graph.connect(fromColor.port(named: "output"), to: try #require(range.findPort(named: "inputFrom")))
        graph.connect(toColor.port(named: "output"), to: try #require(range.findPort(named: "inputTo")))
        graph.connect(try #require(range.findPort(named: "outputArray")), to: try #require(colorStream.findPort(named: "inputArray")))
        graph.connect(try #require(positionRange.findPort(named: "outputArray")), to: try #require(positionStream.findPort(named: "inputArray")))
        graph.connect(try #require(positionStream.findPort(named: "outputStream")), to: points.inputPositions)
        graph.connect(try #require(colorStream.findPort(named: "outputStream")), to: try #require(points.findPort(named: "inputColors")))
        graph.connect(points.outputPoints, to: consumer.input)

        try runFrames(graph, harness, frames: 4)
        return consumer.recorded
    }

    /// The editor order: wire an untyped range into a Float Array to Stream, switch Array to Stream
    /// to Vector 4 and wire it to Points, then wire Colors into the range, rendering in between.
    @Test("Wiring a Color range into Points step by step, rendering between steps")
    func editorOrder() throws
    {
        let harness = try #require(GraphExecutionTestHarness())
        let context = harness.context
        let graph = Graph(context: context)

        let fromColor = ColorPassThroughNode(context: context)
        let toColor = ColorPassThroughNode(context: context)
        let range = ArrayRangeInterpolateNode(context: context, portType: .NumericVirtual)
        let colorStream = ArrayToStreamNode(context: context, strategy: PortType.Float)
        let positionRange = ArrayRangeInterpolateNode(context: context, portType: .Vector3)
        let positionStream = ArrayToStreamNode(context: context, strategy: PortType.Vector3)
        let points = ComposePointsNode(context: context, settings: PointsSettings(hasNormals: false, hasColors: true, hasSizes: false,
                                                                           hasTexcoords: false, hasScales: false, hasRotations: false, hasStrips: false, customAttributes: []))
        let consumer = PointsConsumer(context: context)
        for node in [fromColor, toColor, range, colorStream, positionRange, positionStream, points, consumer] as [Node]
        {
            graph.addNode(node)
        }
        graph.connect(try #require(positionRange.findPort(named: "outputArray")), to: try #require(positionStream.findPort(named: "inputArray")))
        graph.connect(try #require(positionStream.findPort(named: "outputStream")), to: points.inputPositions)
        graph.connect(points.outputPoints, to: consumer.input)

        let renderer = harness.graphRenderer(for: graph)
        try renderer.startExecution()
        defer { try? renderer.stopExecution() }
        var frame = 0
        func render() throws
        {
            for _ in 0..<2
            {
                let commands = try #require(renderer.makeCommandBuffer())
                try renderer.execute(graph: graph, executionInfo: harness.makeExecutionInfo(frameNumber: frame),
                                     renderPassDescriptor: MTLRenderPassDescriptor(), commandBuffer: commands)
                commands.commit()
                commands.waitUntilCompleted()
                frame += 1
            }
        }

        try render()
        graph.connect(try #require(range.findPort(named: "outputArray")), to: try #require(colorStream.findPort(named: "inputArray")))
        try render()
        colorStream.setStrategy(PortType.Vector4.rawValue)
        try render()
        graph.connect(try #require(colorStream.findPort(named: "outputStream")), to: try #require(points.findPort(named: "inputColors")))
        try render()
        graph.connect(fromColor.port(named: "output"), to: try #require(range.findPort(named: "inputFrom")))
        try render()
        graph.connect(toColor.port(named: "output"), to: try #require(range.findPort(named: "inputTo")))
        try render()
        #expect(consumer.recorded.last??.count == 6)
    }

    @Test("Color range → Array to Stream (Vector 4) → Points colors")
    func colorRange() throws
    {
        let recorded = try run(rangeType: .Color)
        #expect(recorded.last??.count == 6)
    }

    @Test("Untyped range that becomes Color → Array to Stream (Vector 4) → Points colors")
    func virtualRangeBecomesColor() throws
    {
        let recorded = try run(rangeType: .NumericVirtual)
        #expect(recorded.last??.count == 6)
    }
}
