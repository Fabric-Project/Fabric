import Testing
import Foundation
import Metal
import simd
@testable import Fabric
import Satin

@Suite("Stream Feedback, Math, Select, Random and Noise", .serialized)
struct StreamOperationTests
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

    /// Wires `outlet` through Stream to Array to a consumer in `graph`, and returns the array port.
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

    /// Runs `frames` frames of `graph` on one renderer, calling `afterFrame` with each frame's index.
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

    /// One frame of `outlet`, read back.
    private func readBack<Element: GPUStreamElement>(_ outlet: Fabric.Port, as element: Element.Type, type: PortType,
                                                     in graph: Graph, _ harness: GraphExecutionTestHarness) throws -> ContiguousArray<Element>?
    {
        let array = readback(outlet, as: element, type: type, in: graph, harness)
        try run(graph, frames: 1, harness)
        return array?.value
    }

    @Test("Stream Math adds a value to every element, and multiply-adds with a one-element B stream applied to all")
    func mathOperates() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }

        let graph = Graph(context: harness.context)
        let add = StreamMathNode(context: harness.context, strategy: PortType.Float)
        (add.findPort(named: "inputA") as NodePort<GPUStream<Float>>?)?.value = try stream([1, 2, 3], harness)
        (add.findPort(named: "inputBValue") as ParameterPort<Float>?)?.value = 10
        graph.addNode(add)
        #expect(try readBack(add.port(named: "outputStream"), as: Float.self, type: .Float, in: graph, harness) == [11, 12, 13])

        let multiplyGraph = Graph(context: harness.context)
        let multiplyAdd = StreamMathNode(context: harness.context, settings: StreamOperandSettings(strategy: PortType.Float.rawValue, sources: ["b": .stream]))
        multiplyAdd.operation = StreamMathOperation.multiplyAdd.rawValue
        (multiplyAdd.findPort(named: "inputA") as NodePort<GPUStream<Float>>?)?.value = try stream([1, 2, 3], harness)
        (multiplyAdd.findPort(named: "inputB") as NodePort<GPUStream<Float>>?)?.value = try stream([2], harness)
        (multiplyAdd.findPort(named: "inputCValue") as ParameterPort<Float>?)?.value = 3
        multiplyGraph.addNode(multiplyAdd)
        #expect(try readBack(multiplyAdd.port(named: "outputStream"), as: Float.self, type: .Float, in: multiplyGraph, harness) == [7, 8, 9])
    }

    @Test("Stream Math's Power and Modulo, and Divide and Modulo by 0 give 0, as Number Math does")
    func mathMatchesNumberMath() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let a: ContiguousArray<Float> = [2, 7, -7, 5]
        let b: ContiguousArray<Float> = [3, 3, 3, 0]
        for operation in [StreamMathOperation.power, .modulo, .divide]
        {
            let graph = Graph(context: harness.context)
            let node = StreamMathNode(context: harness.context, settings: StreamOperandSettings(strategy: PortType.Float.rawValue, sources: ["b": .stream]))
            node.operation = operation.rawValue
            (node.findPort(named: "inputA") as NodePort<GPUStream<Float>>?)?.value = try stream(a, harness)
            (node.findPort(named: "inputB") as NodePort<GPUStream<Float>>?)?.value = try stream(b, harness)
            graph.addNode(node)
            let numberMath = try #require(BinaryMathOperator(rawValue: operation.rawValue))
            let expected = zip(a, b).map { numberMath.perform(lhs: $0, rhs: $1) }
            let actual = try #require(try readBack(node.port(named: "outputStream"), as: Float.self, type: .Float, in: graph, harness))
            #expect(actual.count == expected.count && zip(actual, expected).allSatisfy { abs($0 - $1) < 1e-4 }, "\(operation.rawValue)")
        }
    }

    @Test("Stream Function gives Number Function's result for every element, guards included")
    func functionMatchesNumberFunction() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let a: ContiguousArray<Float> = [-2, -0.5, 0, 0.5, 2]
        for function in UnaryMathOperator.allCases
        {
            let graph = Graph(context: harness.context)
            let node = StreamFunctionNode(context: harness.context, strategy: PortType.Float)
            node.operation = function.rawValue
            (node.findPort(named: "inputA") as NodePort<GPUStream<Float>>?)?.value = try stream(a, harness)
            graph.addNode(node)
            let expected = a.map { function.perform($0) }
            let actual = try #require(try readBack(node.port(named: "outputStream"), as: Float.self, type: .Float, in: graph, harness))
            #expect(actual.count == expected.count && zip(actual, expected).allSatisfy { abs($0 - $1) < 1e-4 }, "\(function.rawValue)")
        }
    }

    @Test("Stream Select picks A where the condition is true and B elsewhere")
    func selectPicks() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let graph = Graph(context: harness.context)
        let select = StreamSelectNode(context: harness.context, strategy: PortType.Vector3)
        select.inputCondition.value = try stream([true, false, true], harness)
        (select.findPort(named: "inputA") as NodePort<GPUStream<simd_float3>>?)?.value = try stream([[1, 1, 1], [2, 2, 2], [3, 3, 3]], harness)
        (select.findPort(named: "inputB") as NodePort<GPUStream<simd_float3>>?)?.value = try stream([[10, 10, 10], [20, 20, 20], [30, 30, 30]], harness)
        graph.addNode(select)
        #expect(try readBack(select.port(named: "outputStream"), as: simd_float3.self, type: .Vector3, in: graph, harness)
                == [[1, 1, 1], [20, 20, 20], [3, 3, 3]])
    }

    @Test("Stream Random gives Count elements in range, the same for the same seed")
    func randomIsSeeded() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }

        func values(seed: Int) throws -> ContiguousArray<simd_float3>?
        {
            let graph = Graph(context: harness.context)
            let random = RandomStreamNode(context: harness.context, strategy: PortType.Vector3)
            random.inputCount.value = 64
            random.inputSeed.value = seed
            (random.findPort(named: "inputMinimum") as ParameterPort<simd_float3>?)?.value = [-2, -2, -2]
            (random.findPort(named: "inputMaximum") as ParameterPort<simd_float3>?)?.value = [2, 2, 2]
            graph.addNode(random)
            return try readBack(random.port(named: "outputStream"), as: simd_float3.self, type: .Vector3, in: graph, harness)
        }

        let first = try #require(try values(seed: 7))
        #expect(first.count == 64)
        #expect(first.allSatisfy { all($0 .>= simd_float3(repeating: -2)) && all($0 .<= simd_float3(repeating: 2)) })
        #expect(Set(first.map(\.x)).count > 32, "values vary")
        #expect(try values(seed: 7) == first)
        #expect(try values(seed: 8) != first)
    }

    @Test("Stream Random's Maximum starts at one")
    func randomMaximumDefault() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let random = RandomStreamNode(context: harness.context, strategy: PortType.Vector2)
        #expect((random.findPort(named: "inputMaximum") as ParameterPort<simd_float2>?)?.value == [1, 1])
    }

    /// Noise at `count` positions of `elementType`, read back as its components, one array per position.
    private func noise(_ elementType: PortType, count: Int = 32, curl: Bool = true, time: Float = 0,
                       _ harness: GraphExecutionTestHarness) throws -> [[Float]]
    {
        let graph = Graph(context: harness.context)
        let noise = StreamNoiseNode(context: harness.context, strategy: elementType)
        noise.inputCurl.value = curl
        noise.inputTime.value = time
        graph.addNode(noise)
        let outlet: Fabric.Port = noise.port(named: "outputNoise")
        func coordinate(_ index: Int, _ axis: Int) -> Float { Float(index) * [0.37, 0.11, 0.23, 0.29][axis] + 0.5 }

        switch elementType
        {
        case .Float:
            (noise.findPort(named: "inputPositions") as NodePort<GPUStream<Float>>?)?.value =
                try stream(ContiguousArray((0 ..< count).map { coordinate($0, 0) }), harness)
            return try #require(try readBack(outlet, as: Float.self, type: .Float, in: graph, harness)).map { [$0] }
        case .Vector2:
            (noise.findPort(named: "inputPositions") as NodePort<GPUStream<simd_float2>>?)?.value =
                try stream(ContiguousArray((0 ..< count).map { simd_float2(coordinate($0, 0), coordinate($0, 1)) }), harness)
            return try #require(try readBack(outlet, as: simd_float2.self, type: .Vector2, in: graph, harness)).map { [$0.x, $0.y] }
        case .Vector4:
            (noise.findPort(named: "inputPositions") as NodePort<GPUStream<simd_float4>>?)?.value =
                try stream(ContiguousArray((0 ..< count).map { simd_float4(coordinate($0, 0), coordinate($0, 1), coordinate($0, 2), coordinate($0, 3)) }), harness)
            return try #require(try readBack(outlet, as: simd_float4.self, type: .Vector4, in: graph, harness)).map { [$0.x, $0.y, $0.z, $0.w] }
        default:
            (noise.findPort(named: "inputPositions") as NodePort<GPUStream<simd_float3>>?)?.value =
                try stream(ContiguousArray((0 ..< count).map { simd_float3(coordinate($0, 0), coordinate($0, 1), coordinate($0, 2)) }), harness)
            return try #require(try readBack(outlet, as: simd_float3.self, type: .Vector3, in: graph, harness)).map { [$0.x, $0.y, $0.z] }
        }
    }

    @Test("Stream Noise gives one finite, varying value per position, with 1 to 4 components, curl or not",
          arguments: [PortType.Float, .Vector2, .Vector3, .Vector4])
    func noiseSamples(elementType: PortType) throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        for curl in [true, false]
        {
            let values = try noise(elementType, curl: curl, harness)
            #expect(values.count == 32)
            #expect(values.allSatisfy { $0.allSatisfy(\.isFinite) })
            for component in values[0].indices
            {
                #expect(Set(values.map { $0[component] }).count > 16, "\(elementType.rawValue), curl \(curl): component \(component) varies")
            }
        }
    }

    @Test("Stream Noise's curl is a unit vector in 2 and 3 components, and in the first three of 4",
          arguments: [PortType.Vector2, .Vector3, .Vector4])
    func noiseCurlIsNormalized(elementType: PortType) throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        for value in try noise(elementType, harness)
        {
            let length = value.prefix(3).reduce(0) { $0 + $1 * $1 }.squareRoot()
            #expect(abs(length - 1) < 0.001)
        }
    }

    @Test("Stream Noise starts at 3 components and keeps its setting through a save")
    func noiseComponentsSaveAndOpen() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        #expect(StreamNoiseNode(context: harness.context).elementType == .Vector3)

        let node = StreamNoiseNode(context: harness.context, strategy: PortType.Vector2)
        let positions = try #require(node.findPort(named: "inputPositions") as NodePort<GPUStream<simd_float2>>?)
        let data = try JSONEncoder().encode(node)
        let decoder = JSONDecoder()
        decoder.context = DecoderContext(documentContext: harness.context)
        let reopened = try decoder.decode(StreamNoiseNode.self, from: data)
        #expect(reopened.elementType == .Vector2)
        #expect((reopened.findPort(named: "inputPositions") as NodePort<GPUStream<simd_float2>>?)?.id == positions.id)
        #expect((reopened.findPort(named: "outputNoise") as Fabric.Port?)?.portType == .Stream(elementType: .Vector2))
    }

    @Test("Random Stream's Maximum starts at one and keeps its value through a save")
    func randomMaximumSavesAndOpens() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let random = RandomStreamNode(context: harness.context, strategy: PortType.Vector2)
        let maximum = try #require(random.findPort(named: "inputMaximum") as NodePort<simd_float2>?)
        #expect(maximum.value == simd_float2(1, 1))
        maximum.value = simd_float2(3, 4)

        let data = try JSONEncoder().encode(random)
        let decoder = JSONDecoder()
        decoder.context = DecoderContext(documentContext: harness.context)
        let reopened = try decoder.decode(RandomStreamNode.self, from: data)
        #expect((reopened.findPort(named: "inputMaximum") as NodePort<simd_float2>?)?.value == simd_float2(3, 4))
    }

    @Test("Stream Noise is fixed at a Time and changes only when Time does")
    func noiseFollowsTime() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let early = try noise(.Vector3, count: 16, time: 0, harness)
        #expect(try noise(.Vector3, count: 16, time: 0, harness) == early, "the same Time gives the same field")
        #expect(try noise(.Vector3, count: 16, time: 1.5, harness) != early, "another Time moves it")
    }

    @Test("Stream Feedback carries a stream from frame to frame, starting from Initial, and Reset starts again")
    func feedbackAccumulates() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let graph = Graph(context: harness.context)
        let feedback = StreamFeedbackNode(context: harness.context, strategy: PortType.Float)
        (feedback.findPort(named: "inputInitial") as NodePort<GPUStream<Float>>?)?.value = try stream([0, 10], harness)
        let increment = StreamMathNode(context: harness.context, strategy: PortType.Float)
        (increment.findPort(named: "inputBValue") as ParameterPort<Float>?)?.value = 1
        graph.addNode(feedback)
        graph.addNode(increment)
        graph.connect(feedback.port(named: "outputStream"), to: increment.port(named: "inputA"))
        graph.connect(increment.port(named: "outputStream"), to: feedback.port(named: "inputStream"))
        let result = readback(increment.port(named: "outputStream"), as: Float.self, type: .Float, in: graph, harness)

        var seen: [ContiguousArray<Float>?] = []
        try run(graph, frames: 3, harness) { _ in seen.append(result?.value) }
        #expect(seen == [[1, 11], [2, 12], [3, 13]])

        feedback.inputReset.value = true
        try run(graph, frames: 1, harness)
        #expect(result?.value == [1, 11])
    }

    @Test("An empty stream stays an empty stream, not a missing one")
    func emptyStreamStaysEmpty() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let graph = Graph(context: harness.context)
        let math = StreamMathNode(context: harness.context, strategy: PortType.Float)
        (math.findPort(named: "inputA") as NodePort<GPUStream<Float>>?)?.value = try stream([], harness)
        graph.addNode(math)
        #expect(try readBack(math.port(named: "outputStream"), as: Float.self, type: .Float, in: graph, harness) == [])
    }

    @Test("Stream Feedback held on Reset sends Initial once, so nothing after it runs again")
    func unchangedFeedbackIsNotResent() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let graph = Graph(context: harness.context)
        let feedback = StreamFeedbackNode(context: harness.context, strategy: PortType.Float)
        (feedback.findPort(named: "inputInitial") as NodePort<GPUStream<Float>>?)?.value = try stream([0], harness)
        feedback.inputReset.value = true
        let increment = StreamMathNode(context: harness.context, strategy: PortType.Float)
        (increment.findPort(named: "inputBValue") as ParameterPort<Float>?)?.value = 1
        graph.addNode(feedback)
        graph.addNode(increment)
        graph.connect(feedback.port(named: "outputStream"), to: increment.port(named: "inputA"))
        graph.connect(increment.port(named: "outputStream"), to: feedback.port(named: "inputStream"))
        _ = readback(increment.port(named: "outputStream"), as: Float.self, type: .Float, in: graph, harness)
        let output = try #require(increment.findPort(named: "outputStream") as NodePort<GPUStream<Float>>?)

        var attributes: [PublishedAttribute?] = []
        try run(graph, frames: 3, harness) { _ in attributes.append(output.value?.attribute) }
        #expect(attributes.count == 3 && attributes.allSatisfy { $0 != nil })
        #expect(attributes[1] === attributes[0] && attributes[2] === attributes[0])
    }
}
