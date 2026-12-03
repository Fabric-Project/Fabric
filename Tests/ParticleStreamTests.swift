import Testing
import Foundation
import Metal
import simd
@testable import Fabric
import Satin

@Suite("Stream Emit, Compact, Attractor and Vortex", .serialized)
struct ParticleStreamTests
{
    /// Pulls whatever it is wired to, so the nodes before it run.
    private final class PullingConsumer: Node
    {
        override class var name: String { "Pulling Consumer" }
        override class var nodeType: Node.NodeType { .Utility }
        override class var nodeExecutionMode: Node.ExecutionMode { .Consumer }
        override class var nodeTimeMode: Node.TimeMode { .None }
        override class var nodeDescription: String { "Pulls values for tests" }
        override class func registerPorts(context: Context) -> [(name: String, port: Fabric.Port)]
        {
            super.registerPorts(context: context) + [("input", NodePort<PortValue>(name: "Value", kind: .Inlet))]
        }
        var input: NodePort<PortValue> { port(named: "input") }
        override func execute(renderer: GraphRenderer, executionInfo: GraphExecutionInfo,
                              renderPassDescriptor: MTLRenderPassDescriptor, commandBuffer: MTLCommandBuffer) throws {}
    }

    private static let value = StreamKernelField(name: "value", elementType: .Float)
    private static let single = StreamListSettings(streams: [value])

    private func stream<Element: GPUStreamElement>(_ values: ContiguousArray<Element>, _ harness: GraphExecutionTestHarness) throws -> GPUStream<Element>
    {
        try GPUStream(attribute: try Element.publishStream(values, allocator: harness.context.gpuAllocator).attribute)
    }

    /// Wires `outlet` through a same-frame Stream to Array to a consumer, and returns the array port.
    private func readback<Element: GPUStreamElement>(_ outlet: Fabric.Port, as _: Element.Type, type: PortType,
                                                     in graph: Graph, _ harness: GraphExecutionTestHarness) -> NodePort<ContiguousArray<Element>>?
    {
        let readback = StreamToArrayNode(context: harness.context, strategy: type)
        readback.executionPolicy = .synchronous
        let consumer = PullingConsumer(context: harness.context)
        graph.addNode(readback)
        graph.addNode(consumer)
        graph.connect(outlet, to: readback.port(named: "inputStream"))
        graph.connect(readback.port(named: "outputArray"), to: consumer.input)
        return readback.findPort(named: "outputArray")
    }

    private func run(_ graph: Graph, frames: Int, _ harness: GraphExecutionTestHarness, afterFrame: (Int) throws -> Void = { _ in }) throws
    {
        let renderer = harness.graphRenderer(for: graph)
        try renderer.startExecution()
        defer { try? renderer.stopExecution() }
        for frame in 0 ..< frames
        {
            let commands = try #require(renderer.makeCommandBuffer())
            try renderer.execute(graph: graph, executionInfo: harness.makeExecutionInfo(frameNumber: frame),
                                 renderPassDescriptor: MTLRenderPassDescriptor(), commandBuffer: commands)
            commands.commit()
            commands.waitUntilCompleted()
            #expect(commands.status == .completed)
            try afterFrame(frame)
        }
    }

    private func floatPort(_ node: Node, _ prefix: String) -> NodePort<GPUStream<Float>>?
    {
        node.findPort(named: prefix + Self.value.name + "." + Self.value.elementTypeName)
    }

    // MARK: Emit

    @Test("Stream Emit appends New after the current stream, dropping what passes Maximum Count", arguments: [10, 4])
    func emitAppends(maximum: Int) throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let graph = Graph(context: harness.context)
        let emit = StreamEmitNode(context: harness.context, settings: Self.single)
        emit.inputMaximum.value = maximum
        floatPort(emit, StreamEmitNode.currentPrefix)?.value = try stream([1, 2, 3], harness)
        floatPort(emit, StreamEmitNode.newPrefix)?.value = try stream([4, 5], harness)
        graph.addNode(emit)
        let output = try #require(floatPort(emit, StreamEmitNode.outputPrefix))
        let result = readback(output, as: Float.self, type: .Float, in: graph, harness)

        try run(graph, frames: 1, harness)
        #expect(result?.value == (maximum == 10 ? [1, 2, 3, 4, 5] : [1, 2, 3, 4]))
    }

    @Test("Stream Emit with no current stream sends only New")
    func emitWithoutCurrent() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let graph = Graph(context: harness.context)
        let emit = StreamEmitNode(context: harness.context, settings: Self.single)
        floatPort(emit, StreamEmitNode.newPrefix)?.value = try stream([7, 8], harness)
        graph.addNode(emit)
        let result = readback(try #require(floatPort(emit, StreamEmitNode.outputPrefix)), as: Float.self, type: .Float, in: graph, harness)

        try run(graph, frames: 1, harness)
        #expect(result?.value == [7, 8])
    }

    // MARK: Compact

    @Test("Stream Compact keeps the elements whose Keep is true, in order, and everything with Keep unwired")
    func compactKeeps() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let graph = Graph(context: harness.context)
        let compact = StreamCompactNode(context: harness.context, settings: Self.single)
        let values: ContiguousArray<Float> = [5, 1, 7, 2, 9]
        floatPort(compact, StreamCompactNode.inputPrefix)?.value = try stream(values, harness)
        compact.inputKeep.value = try stream([true, false, true, false, true], harness)
        graph.addNode(compact)
        let result = readback(try #require(floatPort(compact, StreamCompactNode.outputPrefix)), as: Float.self, type: .Float, in: graph, harness)

        try run(graph, frames: 1, harness)
        #expect(result?.value == [5, 7, 9])

        compact.inputKeep.value = nil
        try run(graph, frames: 1, harness)
        #expect(result?.value == values)
    }

    @Test("Stream Compact drops the same elements from every stream, across more than one scan block")
    func compactKeepsStreamsAligned() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let graph = Graph(context: harness.context)
        let index = StreamKernelField(name: "index", elementType: .Float)
        let twice = StreamKernelField(name: "twice", elementType: .Vector3)
        let compact = StreamCompactNode(context: harness.context, settings: StreamListSettings(streams: [index, twice]))
        let count = 3_000
        let indices = ContiguousArray((0 ..< count).map { Float($0) })
        (compact.findPort(named: StreamCompactNode.inputPrefix + "index." + index.elementTypeName) as NodePort<GPUStream<Float>>?)?.value = try stream(indices, harness)
        (compact.findPort(named: StreamCompactNode.inputPrefix + "twice." + twice.elementTypeName) as NodePort<GPUStream<simd_float3>>?)?.value =
            try stream(ContiguousArray(indices.map { simd_float3(repeating: $0 * 2) }), harness)
        // Keep every third element.
        compact.inputKeep.value = try stream(ContiguousArray((0 ..< count).map { $0 % 3 == 0 }), harness)
        graph.addNode(compact)
        let kept = readback(try #require(compact.findPort(named: StreamCompactNode.outputPrefix + "index." + index.elementTypeName)),
                            as: Float.self, type: .Float, in: graph, harness)
        let doubled = readback(try #require(compact.findPort(named: StreamCompactNode.outputPrefix + "twice." + twice.elementTypeName)),
                               as: simd_float3.self, type: .Vector3, in: graph, harness)

        try run(graph, frames: 1, harness)
        let expected = ContiguousArray(stride(from: 0, to: count, by: 3).map { Float($0) })
        #expect(kept?.value == expected)
        #expect(doubled?.value == ContiguousArray(expected.map { simd_float3(repeating: $0 * 2) }))
    }

    // MARK: A particle loop

    /// Two particles born each frame, one second older each frame, gone at three: the count climbs
    /// to six and stays there, and the oldest are always the first.
    @Test("Feedback → Emit → age → Compact keeps a steady population")
    func emitAgeCompactLoop() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let graph = Graph(context: harness.context)
        let feedback = StreamFeedbackNode(context: harness.context, strategy: PortType.Float)
        let emit = StreamEmitNode(context: harness.context, settings: Self.single)
        floatPort(emit, StreamEmitNode.newPrefix)?.value = try stream([0, 0], harness)
        let age = StreamMathNode(context: harness.context, strategy: PortType.Float)
        (age.findPort(named: "inputBValue") as ParameterPort<Float>?)?.value = 1
        let compact = StreamCompactNode(context: harness.context, settings: Self.single)
        // Alive while younger than 3.5.
        let young = StreamCompareNode(context: harness.context, strategy: PortType.Float)
        (young.findPort(named: "inputBValue") as ParameterPort<Float>?)?.value = 3.5
        for node in [feedback, emit, age, young, compact] as [Node] { graph.addNode(node) }

        graph.connect(feedback.port(named: "outputStream"), to: try #require(floatPort(emit, StreamEmitNode.currentPrefix)))
        graph.connect(try #require(floatPort(emit, StreamEmitNode.outputPrefix)), to: age.port(named: "inputA"))
        graph.connect(age.port(named: "outputStream"), to: try #require(floatPort(compact, StreamCompactNode.inputPrefix)))
        graph.connect(age.port(named: "outputStream"), to: young.port(named: "inputA"))
        graph.connect(young.port(named: "outputStream"), to: compact.inputKeep)
        let alive = try #require(floatPort(compact, StreamCompactNode.outputPrefix))
        graph.connect(alive, to: feedback.port(named: "inputStream"))
        let result = readback(alive, as: Float.self, type: .Float, in: graph, harness)

        var seen: [ContiguousArray<Float>?] = []
        try run(graph, frames: 5, harness) { _ in seen.append(result?.value) }
        #expect(seen == [[1, 1], [2, 2, 1, 1], [3, 3, 2, 2, 1, 1], [3, 3, 2, 2, 1, 1], [3, 3, 2, 2, 1, 1]])
    }

    // MARK: Points motion

    /// Records the points it's wired to every frame.
    private final class PointsRecorder: Node
    {
        override class var name: String { "Points Recorder" }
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

    private func pointsGraph(_ harness: GraphExecutionTestHarness, settings: PointsSettings = .positionsOnly) -> (Graph, ComposePointsNode, PointsRecorder)
    {
        let graph = Graph(context: harness.context)
        let points = ComposePointsNode(context: harness.context, settings: settings)
        let recorder = PointsRecorder(context: harness.context)
        graph.addNode(points)
        graph.addNode(recorder)
        graph.connect(points.outputPoints, to: recorder.input)
        return (graph, points, recorder)
    }

    /// The x of each element of a GPU-only float3 attribute.
    private func xs(_ attribute: PublishedAttribute?, _ harness: GraphExecutionTestHarness) throws -> [Float]
    {
        let attribute = try #require(attribute)
        let device = harness.context.device
        let length = attribute.count * attribute.layout.byteStride
        let shared = try #require(device.makeBuffer(length: max(length, 4), options: .storageModeShared))
        let commands = try #require(device.makeCommandQueue()?.makeCommandBuffer())
        let blit = try #require(commands.makeBlitCommandEncoder())
        blit.copy(from: attribute.buffer, sourceOffset: attribute.layout.byteOffset, to: shared, destinationOffset: 0, size: length)
        blit.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        return (0 ..< attribute.count).map { (shared.contents() + $0 * attribute.layout.byteStride).load(as: Float.self) }
    }

    private func line(_ xs: [Float]) -> ContiguousArray<simd_float3>
    {
        ContiguousArray(xs.map { simd_float3($0, 0, 0) })
    }

    @Test("Track Motion gives last frame's positions as each point's previous one, then settles once they stop")
    func pointsTrackMotion() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let (graph, points, recorder) = pointsGraph(harness)
        let first = try stream(line([0, 1]), harness)
        let second = try stream(line([5, 6]), harness)
        points.inputPositions.value = first

        try run(graph, frames: 1, harness)
        points.inputPositions.value = second
        try run(graph, frames: 3, harness)

        let previous = recorder.recorded.map { $0?.attribute(.previousPosition) }
        #expect(recorder.recorded.count == 4)
        #expect(previous[0] === first.attribute, "With nothing before, the points come from where they are")
        #expect(previous[1] === first.attribute, "Moved points come from last frame's positions")
        #expect(previous[2] === second.attribute, "Once the positions stop changing, the points stop moving")
        #expect(previous[3] === second.attribute)
    }

    @Test("A point past last frame's count comes from where it is")
    func pointsTrackMotionAsTheyGrow() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let (graph, points, recorder) = pointsGraph(harness)
        points.inputPositions.value = try stream(line([0, 1]), harness)
        try run(graph, frames: 1, harness)
        points.inputPositions.value = try stream(line([10, 11, 12]), harness)
        try run(graph, frames: 1, harness)

        #expect(try xs(recorder.recorded.last??.attribute(.previousPosition), harness) == [0, 1, 12])
    }

    @Test("Track Motion matches a GPU-written count: points past last frame's live count come from where they are")
    func pointsTrackMotionWithGPUCounts() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let graph = Graph(context: harness.context)
        let emit = StreamEmitNode(context: harness.context, settings: StreamListSettings(streams: [StreamKernelField(name: "position", elementType: .Vector3)]))
        let current = try #require(emit.findPort(named: StreamEmitNode.currentPrefix + "position.Vector 3") as NodePort<GPUStream<simd_float3>>?)
        let new = try #require(emit.findPort(named: StreamEmitNode.newPrefix + "position.Vector 3") as NodePort<GPUStream<simd_float3>>?)
        let points = ComposePointsNode(context: harness.context)
        let recorder = PointsRecorder(context: harness.context)
        for node in [emit, points, recorder] as [Node] { graph.addNode(node) }
        graph.connect(try #require(emit.findPort(named: StreamEmitNode.outputPrefix + "position.Vector 3") as Fabric.Port?), to: points.inputPositions)
        graph.connect(points.outputPoints, to: recorder.input)

        // A GPU-counted [0, 1], then [10, 11] with [12] appended.
        new.value = try stream(line([0, 1]), harness)
        try run(graph, frames: 1, harness)
        current.value = try stream(line([10, 11]), harness)
        new.value = try stream(line([12]), harness)
        try run(graph, frames: 1, harness)

        #expect(try xs(recorder.recorded.last??.attribute(.previousPosition), harness) == [0, 1, 12])
    }

    @Test("Wired Previous Positions are used as they are, and without Track Motion there are none")
    func pointsPreviousPositionsInput() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let wiredSettings = PointsSettings(hasNormals: false, hasColors: false, hasSizes: false, hasTexcoords: false, hasScales: false, hasRotations: false,
                                           customAttributes: [], tracksMotion: true, hasPreviousPositions: true)
        let (graph, points, recorder) = pointsGraph(harness, settings: wiredSettings)
        let previous = try stream(line([-1, -2]), harness)
        points.inputPositions.value = try stream(line([0, 1]), harness)
        (points.findPort(named: "inputPreviousPositions") as NodePort<GPUStream<simd_float3>>?)?.value = previous
        try run(graph, frames: 1, harness)
        #expect(recorder.recorded.last??.attribute(.previousPosition) === previous.attribute)

        let (untracked, untrackedPoints, untrackedRecorder) = pointsGraph(harness, settings: PointsSettings(
            hasNormals: false, hasColors: false, hasSizes: false, hasTexcoords: false, hasScales: false, hasRotations: false, customAttributes: [], tracksMotion: false))
        untrackedPoints.inputPositions.value = try stream(line([0, 1]), harness)
        try run(untracked, frames: 1, harness)
        #expect(untrackedRecorder.recorded.last??.attribute(.previousPosition) == nil)
    }

    // MARK: Forces

    @Test("Stream Attractor pulls toward Center, fading over Radius, and pushes with a negative Strength")
    func attractorPulls() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let graph = Graph(context: harness.context)
        let attractor = StreamAttractorNode(context: harness.context)
        attractor.inputPositions.value = try stream([simd_float3(2, 0, 0), simd_float3(0, 0, 0), simd_float3(0, 6, 0)], harness)
        attractor.inputRadius.value = 4
        graph.addNode(attractor)
        let result = readback(attractor.outputForce, as: simd_float3.self, type: .Vector3, in: graph, harness)

        try run(graph, frames: 1, harness)
        #expect(result?.value == [simd_float3(-0.5, 0, 0), .zero, .zero])

        attractor.inputRadius.value = 0
        attractor.inputStrength.value = -2
        try run(graph, frames: 1, harness)
        #expect(result?.value == [simd_float3(2, 0, 0), .zero, simd_float3(0, 2, 0)])
    }

    @Test("Stream Vortex turns around Axis, and Pull draws toward it")
    func vortexTurns() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let graph = Graph(context: harness.context)
        let vortex = StreamVortexNode(context: harness.context)
        vortex.inputPositions.value = try stream([simd_float3(1, 5, 0), simd_float3(0, 0, 2)], harness)
        graph.addNode(vortex)
        let result = readback(vortex.outputForce, as: simd_float3.self, type: .Vector3, in: graph, harness)

        try run(graph, frames: 1, harness)
        #expect(result?.value == [simd_float3(0, 0, -1), simd_float3(1, 0, 0)])

        vortex.inputStrength.value = 0
        vortex.inputPull.value = 1
        try run(graph, frames: 1, harness)
        #expect(result?.value == [simd_float3(-1, 0, 0), simd_float3(0, 0, -1)])
    }
}
