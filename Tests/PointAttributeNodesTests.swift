import Testing
import Foundation
import Metal
import simd
@testable import Fabric
import Satin

@Suite("Points Index, Get and Points Set Attribute", .serialized)
struct PointAttributeNodesTests
{
    /// Pulls whatever it is wired to, so the nodes before it run.
    private final class PullingConsumer: Node
    {
        override class var name: String { "Pulling Consumer" }
        override class var nodeType: Node.NodeType { .Debug }
        override class var nodeExecutionMode: Node.ExecutionMode { .Consumer }
        override class var nodeTimeMode: Node.TimeMode { .None }
        override class var nodeDescription: String { "Pulls values for tests" }
        override class func registerPorts(context: Context) -> [(name: String, port: Fabric.Port)]
        {
            super.registerPorts(context: context) + [("input", NodePort<PortValue>(name: "Value", kind: .Inlet))]
        }
        var input: NodePort<PortValue> { port(named: "input") }
    }

    private func stream<Element: GPUStreamElement>(_ values: ContiguousArray<Element>, _ harness: GraphExecutionTestHarness) throws -> GPUStream<Element>
    {
        try GPUStream(attribute: try Element.publishStream(values, allocator: harness.context.gpuAllocator).attribute)
    }

    private func points(count: Int, _ harness: GraphExecutionTestHarness) throws -> Satin.Points
    {
        try Satin.Points(positions: ContiguousArray((0 ..< count).map { simd_float3(Float($0), 0, 0) }), allocator: harness.context.gpuAllocator)
    }

    /// One frame of `graph`, with `outlets` read back through Stream to Array.
    private func readBack(_ outlets: [Fabric.Port], in graph: Graph, _ harness: GraphExecutionTestHarness) throws -> [ContiguousArray<Float>?]
    {
        let arrays: [NodePort<ContiguousArray<Float>>?] = outlets.map { outlet in
            let readback = StreamToArrayNode(context: harness.context, strategy: PortType.Float)
            readback.executionPolicy = .synchronous
            let consumer = PullingConsumer(context: harness.context)
            graph.addNode(readback)
            graph.addNode(consumer)
            graph.connect(outlet, to: readback.port(named: "inputStream"))
            graph.connect(readback.port(named: "outputArray"), to: consumer.input)
            return readback.findPort(named: "outputArray")
        }

        let renderer = harness.graphRenderer(for: graph)
        try renderer.startExecution()
        defer { try? renderer.stopExecution() }
        let commands = try #require(renderer.makeCommandBuffer())
        try renderer.execute(graph: graph, executionInfo: harness.makeExecutionInfo(frameNumber: 0),
                             renderPassDescriptor: MTLRenderPassDescriptor(), commandBuffer: commands)
        commands.commit()
        commands.waitUntilCompleted()
        #expect(commands.status == .completed)
        return arrays.map { $0?.value }
    }

    // MARK: - Points Index

    @Test("Points Index numbers every point, and Fraction runs from 0 to 1")
    func pointIndexNumbersPoints() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let graph = Graph(context: harness.context)
        let index = PointIndexNode(context: harness.context)
        index.inputPoints.value = try points(count: 4, harness)
        graph.addNode(index)

        let values = try readBack([index.outputFraction], in: graph, harness)
        let indices = try #require(index.outputIndex.value)
        #expect(Int.readStream(indices.attribute.buffer.contents(), layout: indices.attribute.layout, count: indices.count.capacity) == [0, 1, 2, 3],
                "Index is an Int stream, as Stream Index's is")
        let fraction = try #require(values[0])
        #expect(fraction.count == 4)
        let expectedFractions: [Float] = [0, 1.0 / 3.0, 2.0 / 3.0, 1]
        for (value, expected) in zip(fraction, expectedFractions)
        {
            #expect(abs(value - expected) < 1e-6)
        }
    }

    @Test("Stream Index's Fraction runs from 0 to 1, as Points Index's does")
    func streamIndexFraction() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let graph = Graph(context: harness.context)
        let index = StreamIndexNode(context: harness.context, strategy: PortType.Vector3)
        let positions: NodePort<GPUStream<simd_float3>> = index.port(named: "inputStream")
        positions.value = try stream(ContiguousArray((0 ..< 4).map { simd_float3(Float($0), 0, 0) }), harness)
        graph.addNode(index)

        let values = try readBack([index.outputFraction], in: graph, harness)
        let fraction = try #require(values[0])
        let expectedFractions: [Float] = [0, 1.0 / 3.0, 2.0 / 3.0, 1]
        #expect(fraction.count == 4)
        for (value, expected) in zip(fraction, expectedFractions)
        {
            #expect(abs(value - expected) < 1e-6)
        }
    }

    @Test("Points Index streams carry the points' GPU count")
    func pointIndexKeepsAGPUCount() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let arguments = try #require(harness.context.device.makeBuffer(length: 16, options: .storageModeShared))
        let drawArguments = try DrawArguments(buffer: arguments, offset: 0)
        let position = try PublishedAttribute.publishing(ContiguousArray(repeating: simd_float3.zero, count: 3), scalar: .float32, components: 3,
                                                         allocator: harness.context.gpuAllocator)
        let counted = try Satin.Points(attributes: [(.position, position)], bounds: nil, drawArguments: drawArguments)

        let graph = Graph(context: harness.context)
        let index = PointIndexNode(context: harness.context)
        index.inputPoints.value = counted
        graph.addNode(index)
        // The GPU count is 0 in a zeroed buffer, so nothing reads back; the count is what matters.
        _ = try readBack([index.outputFraction], in: graph, harness)

        #expect(index.outputIndex.value?.count == .gpu(drawArguments, capacity: 3))
        #expect(index.outputFraction.value?.count == .gpu(drawArguments, capacity: 3))
    }

    // MARK: - Points Set Attribute

    @Test("Points Set Attribute adds a color per point without copying, keeping the rest")
    func setsAColorPerPoint() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let node = SetPointAttributeNode(context: harness.context)
        #expect(node.ports.map(\.name) == ["Points", "Color", "Points"])

        let input = try points(count: 3, harness)
        let colors = try stream(ContiguousArray([simd_float4(1, 0, 0, 1), simd_float4(0, 1, 0, 1), simd_float4(0, 0, 1, 1)]), harness)
        node.inputPoints.value = input
        try #require(node.findPort(named: "inputStream") as NodePort<GPUStream<simd_float4>>?).value = colors
        try harness.execute(node)

        let output = try #require(node.outputPoints.value)
        #expect(output.position === input.position)
        #expect(output.attribute(.color) === colors.attribute)
        #expect(node.deriveStatuses().isEmpty)

        // Setting it again replaces it.
        let otherColors = try stream(ContiguousArray(repeating: simd_float4(1, 1, 1, 1), count: 3), harness)
        node.inputPoints.value = output
        try #require(node.findPort(named: "inputStream") as NodePort<GPUStream<simd_float4>>?).value = otherColors
        try harness.execute(node)
        let replaced = try #require(node.outputPoints.value)
        #expect(replaced.attribute(.color) === otherColors.attribute)
        #expect(replaced.attributes.count == 2)
    }

    @Test("Points Set Attribute passes the points through, with a warning, when the stream's count differs")
    func differentCountsPassThrough() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let node = SetPointAttributeNode(context: harness.context,
                                         settings: PointAttributeSettings(attribute: .size, customAttribute: PointsCustomAttribute(name: "value", components: 1)))
        let input = try points(count: 3, harness)
        node.inputPoints.value = input
        try #require(node.findPort(named: "inputStream") as NodePort<GPUStream<Float>>?).value = try stream(ContiguousArray<Float>([1, 2]), harness)
        try harness.execute(node)

        #expect(node.outputPoints.value == input)
        #expect(node.deriveStatuses().count == 1)
    }

    @Test("Points Set Attribute's stream takes the attribute's type, on the same port")
    func settingsTypeTheStream() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let node = SetPointAttributeNode(context: harness.context)
        let streamID = try #require(node.findPort(named: "inputStream") as Fabric.Port?).id

        node.setSettings(PointAttributeSettings(attribute: .rotation, customAttribute: PointsCustomAttribute(name: "value", components: 1)))
        let rotation = try #require(node.findPort(named: "inputStream") as Fabric.Port?)
        #expect(rotation.portType == .Stream(elementType: .Vector4))
        #expect(rotation.id == streamID)

        node.setSettings(PointAttributeSettings(attribute: .custom, customAttribute: PointsCustomAttribute(name: "heat", components: 2)))
        let heat = try #require(node.findPort(named: "inputStream") as Fabric.Port?)
        #expect(heat.portType == .Stream(elementType: .Vector2))
        #expect(heat.name == "heat")
        #expect(node.subtitle == "heat")

        let input = try points(count: 2, harness)
        node.inputPoints.value = input
        try #require(node.findPort(named: "inputStream") as NodePort<GPUStream<simd_float2>>?).value = try stream(ContiguousArray([simd_float2(0, 1), simd_float2(2, 3)]), harness)
        try harness.execute(node)
        #expect(node.outputPoints.value?.attribute(.custom("heat")) != nil)
    }

    @Test("Points Set Attribute passes the points through when the stream isn't wired")
    func unwiredStreamPassesThrough() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let node = SetPointAttributeNode(context: harness.context)
        let input = try points(count: 2, harness)
        node.inputPoints.value = input
        try harness.execute(node)
        #expect(node.outputPoints.value == input)
    }

    // MARK: - Points Get Attribute

    @Test("Points Get Attribute gives the attribute's own buffer as a stream, keeping a GPU count")
    func getsAnAttributeAsAStream() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let position = try PublishedAttribute.publishing(ContiguousArray(repeating: simd_float3.zero, count: 2), scalar: .float32, components: 3,
                                                         allocator: harness.context.gpuAllocator)
        let colors = try PublishedAttribute.publishing(ContiguousArray([simd_float4(1, 0, 0, 1), simd_float4(0, 1, 0, 1)]), scalar: .float32,
                                                       components: 4, allocator: harness.context.gpuAllocator)
        let arguments = try #require(harness.context.device.makeBuffer(length: 16, options: .storageModeShared))
        let drawArguments = try DrawArguments(buffer: arguments, offset: 0)
        let points = try Satin.Points(attributes: [(.position, position), (.color, colors)], bounds: nil,
                                      drawArguments: drawArguments)

        let node = GetPointAttributeNode(context: harness.context)
        #expect(node.ports.map(\.name) == ["Points", "Color"])
        node.inputPoints.value = points
        try harness.execute(node)

        let stream = try #require((node.findPort(named: "outputStream") as NodePort<GPUStream<simd_float4>>?)?.value)
        #expect(stream.attribute === colors)
        #expect(stream.count == .gpu(drawArguments, capacity: 2))
        #expect(node.deriveStatuses().isEmpty)
    }

    @Test("Points Get Attribute warns and gives nothing when the points lack the attribute")
    func missingAttributeGivesNothing() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let node = GetPointAttributeNode(context: harness.context,
                                         settings: PointAttributeSettings(attribute: .custom, customAttribute: PointsCustomAttribute(name: "heat", components: 1)))
        #expect(try #require(node.findPort(named: "outputStream") as Fabric.Port?).portType == .Stream(elementType: .Float))
        node.inputPoints.value = try points(count: 2, harness)
        try harness.execute(node)

        #expect((node.findPort(named: "outputStream") as NodePort<GPUStream<Float>>?)?.value == nil)
        #expect(node.deriveStatuses().count == 1)
    }

    @Test("Set then Points Get Attribute round-trips a custom attribute's buffer")
    func setThenGetRoundTrips() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let settings = PointAttributeSettings(attribute: .custom, customAttribute: PointsCustomAttribute(name: "wind", components: 3))
        let set = SetPointAttributeNode(context: harness.context, settings: settings)
        let wind = try stream(ContiguousArray([simd_float3(1, 2, 3), simd_float3(4, 5, 6)]), harness)
        set.inputPoints.value = try points(count: 2, harness)
        try #require(set.findPort(named: "inputStream") as NodePort<GPUStream<simd_float3>>?).value = wind
        try harness.execute(set)

        let get = GetPointAttributeNode(context: harness.context, settings: settings)
        get.inputPoints.value = set.outputPoints.value
        try harness.execute(get)
        #expect((get.findPort(named: "outputStream") as NodePort<GPUStream<simd_float3>>?)?.value?.attribute === wind.attribute)
    }
}
