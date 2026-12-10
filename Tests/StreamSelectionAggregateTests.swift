import Testing
import Foundation
import Metal
import simd
@testable import Fabric
import Satin

@Suite("Stream Compare, Logic, Range, Remap, Transform, Sample, Reduce, Scan and Bounds", .serialized)
struct StreamSelectionAggregateTests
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

    /// One frame of `node` with `outlet` read back through Stream to Array.
    private func readBack<Element: GPUStreamElement>(_ node: Node, _ outlet: String = "outputStream", as element: Element.Type, type: PortType,
                                                     _ harness: GraphExecutionTestHarness) throws -> ContiguousArray<Element>?
    {
        let source: Fabric.Port = try #require(node.findPort(named: outlet))
        return try readBack(source, nodes: [node], as: element, type: type, harness)
    }

    /// One frame of `nodes`, joined by `wiring` (outlet, inlet), with `outlet` read back through
    /// Stream to Array.
    private func readBack<Element: GPUStreamElement>(_ outlet: Fabric.Port, nodes: [Node], as _: Element.Type, type: PortType,
                                                     _ harness: GraphExecutionTestHarness,
                                                     wiring: [(Fabric.Port, Fabric.Port)] = []) throws -> ContiguousArray<Element>?
    {
        let graph = Graph(context: harness.context)
        let readback = StreamToArrayNode(context: harness.context, strategy: type)
        readback.executionPolicy = .synchronous
        let consumer = PullingConsumer(context: harness.context)
        for node in nodes { graph.addNode(node) }
        for (from, to) in wiring { graph.connect(from, to: to) }
        graph.addNode(readback)
        graph.addNode(consumer)
        graph.connect(outlet, to: readback.port(named: "inputStream"))
        graph.connect(readback.port(named: "outputArray"), to: consumer.input)
        let array: NodePort<ContiguousArray<Element>>? = readback.findPort(named: "outputArray")

        let renderer = harness.graphRenderer(for: graph)
        try renderer.startExecution()
        defer { try? renderer.stopExecution() }
        let commands = try #require(renderer.makeCommandBuffer())
        try renderer.execute(graph: graph, executionInfo: harness.makeExecutionInfo(frameNumber: 0),
                             renderPassDescriptor: MTLRenderPassDescriptor(), commandBuffer: commands)
        commands.commit()
        commands.waitUntilCompleted()
        #expect(commands.status == .completed)
        return array?.value
    }

    private func set<Element: GPUStreamElement>(_ node: Node, _ name: String, _ values: ContiguousArray<Element>, _ harness: GraphExecutionTestHarness) throws
    {
        let port: NodePort<GPUStream<Element>> = try #require(node.findPort(named: name))
        port.value = try stream(values, harness)
    }

    private func setValue<Value: PortValueRepresentable>(_ node: Node, _ name: String, _ value: Value) throws
    {
        let port: NodePort<Value> = try #require(node.findPort(named: name))
        port.value = value
    }

    // MARK: Compare and Logic

    @Test("Stream Compare compares with a value, and Float Equal counts Tolerance")
    func compareWithValue() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let less = StreamCompareNode(context: harness.context, strategy: PortType.Float)
        try set(less, "inputA", [1, 2, 3] as ContiguousArray<Float>, harness)
        try setValue(less, "inputBValue", Float(2))
        #expect(try readBack(less, as: Bool.self, type: .Bool, harness) == [true, false, false])

        let equal = StreamCompareNode(context: harness.context, settings: StreamOperandSettings(strategy: PortType.Float.rawValue, sources: [:]))
        equal.operation = StreamCompareNode.equal
        try set(equal, "inputA", [1, 1.05, 1.2] as ContiguousArray<Float>, harness)
        try setValue(equal, "inputBValue", Float(1))
        try setValue(equal, "inputToleranceValue", Float(0.1))
        #expect(try readBack(equal, as: Bool.self, type: .Bool, harness) == [true, true, false])
    }

    @Test("Stream Compare broadcasts a one-element B stream and compares Ints exactly")
    func compareWithStream() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let compare = StreamCompareNode(context: harness.context, settings: StreamOperandSettings(strategy: PortType.Int.rawValue, sources: ["b": .stream]))
        compare.operation = StreamCompareNode.greaterThanOrEqual
        try set(compare, "inputA", [-5, 3, 4, 7] as ContiguousArray<Int>, harness)
        try set(compare, "inputB", [4] as ContiguousArray<Int>, harness)
        #expect(try readBack(compare, as: Bool.self, type: .Bool, harness) == [false, false, true, true])
    }

    @Test("A shorter B stream repeats its last element, with a warning")
    func shorterOperandRepeatsLast() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let compare = StreamCompareNode(context: harness.context, settings: StreamOperandSettings(strategy: PortType.Float.rawValue, sources: ["b": .stream]))
        compare.operation = StreamCompareNode.lessThan
        try set(compare, "inputA", [1, 2, 3] as ContiguousArray<Float>, harness)
        try set(compare, "inputB", [2, 3] as ContiguousArray<Float>, harness)
        #expect(try readBack(compare, as: Bool.self, type: .Bool, harness) == [true, true, false])
        #expect(compare.deriveStatuses().contains { if case .warning = $0 { return true } else { return false } })
    }

    @Test("A one-element A applies to every element of a longer B, as a one-element B does to A")
    func oneElementAApplies() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let compare = StreamCompareNode(context: harness.context, settings: StreamOperandSettings(strategy: PortType.Float.rawValue, sources: ["b": .stream]))
        compare.operation = StreamCompareNode.lessThan
        try set(compare, "inputA", [2] as ContiguousArray<Float>, harness)
        try set(compare, "inputB", [1, 2, 3] as ContiguousArray<Float>, harness)
        #expect(try readBack(compare, as: Bool.self, type: .Bool, harness) == [false, false, true])
        #expect(compare.deriveStatuses().isEmpty)
    }

    @Test("Stream Logic combines Bool streams, and Not ignores B")
    func logicCombines() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let xor = StreamLogicNode(context: harness.context, settings: StreamOperandSettings(strategy: PortType.Bool.rawValue, sources: ["b": .stream]))
        xor.operation = StreamLogicNode.xor
        try set(xor, "inputA", [true, true, false, false] as ContiguousArray<Bool>, harness)
        try set(xor, "inputB", [true, false, true, false] as ContiguousArray<Bool>, harness)
        #expect(try readBack(xor, as: Bool.self, type: .Bool, harness) == [false, true, true, false])

        let not = StreamLogicNode(context: harness.context, settings: StreamOperandSettings(strategy: PortType.Bool.rawValue, sources: [:]))
        not.operation = StreamLogicNode.not
        try setValue(not, "inputBValue", true)
        try set(not, "inputA", [true, false] as ContiguousArray<Bool>, harness)
        #expect(try readBack(not, as: Bool.self, type: .Bool, harness) == [false, true])
    }

    // MARK: Operand values

    @Test("An operand's value comes back after its source was Stream, and after saving and opening")
    func operandValueIsRemembered() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let compare = StreamCompareNode(context: harness.context, strategy: PortType.Float)
        try setValue(compare, "inputBValue", Float(7))
        compare.setSource(.stream, for: "b")
        let valuePort: Fabric.Port? = compare.findPort(named: "inputBValue")
        #expect(valuePort == nil)

        let data = try JSONEncoder().encode(compare)
        let decoder = JSONDecoder()
        decoder.context = DecoderContext(documentContext: harness.context)
        let opened = try decoder.decode(StreamCompareNode.self, from: data)
        opened.setSource(.value, for: "b")
        let restored: NodePort<Float>? = opened.findPort(named: "inputBValue")
        #expect(restored?.value == 7)

        compare.setSource(.value, for: "b")
        let back: NodePort<Float>? = compare.findPort(named: "inputBValue")
        #expect(back?.value == 7)
    }

    @Test("An operand with a default keeps its value through saving and opening")
    func operandValueWithDefaultSavesAndOpens() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let remap = StreamRemapNode(context: harness.context, strategy: PortType.Float)
        try setValue(remap, "inputInputMaximumValue", Float(4))
        try setValue(remap, "inputOutputMaximumValue", Float(5))

        let data = try JSONEncoder().encode(remap)
        let decoder = JSONDecoder()
        decoder.context = DecoderContext(documentContext: harness.context)
        let opened = try decoder.decode(StreamRemapNode.self, from: data)
        let inputMaximum: NodePort<Float>? = opened.findPort(named: "inputInputMaximumValue")
        let outputMaximum: NodePort<Float>? = opened.findPort(named: "inputOutputMaximumValue")
        #expect(inputMaximum?.value == 4)
        #expect(outputMaximum?.value == 5)

        let fresh = StreamRemapNode(context: harness.context, strategy: PortType.Float)
        let defaultMaximum: NodePort<Float>? = fresh.findPort(named: "inputOutputMaximumValue")
        #expect(defaultMaximum?.value == 1, "a new node still starts at its default")
    }

    // MARK: Range, Remap, Transform

    @Test("Stream Range includes or excludes its bounds, inverts, and treats Minimum above Maximum as empty")
    func rangeTests() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let range = StreamRangeNode(context: harness.context, strategy: PortType.Float)
        try set(range, "inputA", [-1, 0, 0.5, 1, 2] as ContiguousArray<Float>, harness)
        #expect(try readBack(range, as: Bool.self, type: .Bool, harness) == [false, true, true, true, false])

        let exclusive = StreamRangeNode(context: harness.context, strategy: PortType.Float)
        try set(exclusive, "inputA", [-1, 0, 0.5, 1, 2] as ContiguousArray<Float>, harness)
        try setValue(exclusive, "inputIncludeMinimum", false)
        try setValue(exclusive, "inputInvert", true)
        #expect(try readBack(exclusive, as: Bool.self, type: .Bool, harness) == [true, true, false, false, true])

        let reversed = StreamRangeNode(context: harness.context, strategy: PortType.Float)
        try set(reversed, "inputA", [0, 0.5, 1] as ContiguousArray<Float>, harness)
        try setValue(reversed, "inputMinimumValue", Float(1))
        try setValue(reversed, "inputMaximumValue", Float(0))
        #expect(try readBack(reversed, as: Bool.self, type: .Bool, harness) == [false, false, false])
    }

    @Test("Stream Remap maps between intervals, backwards ones included, clamps, and maps a zero-width input to Output Minimum")
    func remapTests() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let remap = StreamRemapNode(context: harness.context, strategy: PortType.Float)
        try set(remap, "inputA", [0, 0.5, 1, 2] as ContiguousArray<Float>, harness)
        try setValue(remap, "inputOutputMinimumValue", Float(10))
        try setValue(remap, "inputOutputMaximumValue", Float(0))
        #expect(try readBack(remap, as: Float.self, type: .Float, harness) == [10, 5, 0, -10])

        let clamped = StreamRemapNode(context: harness.context, strategy: PortType.Float)
        try set(clamped, "inputA", [-1, 0.25, 2] as ContiguousArray<Float>, harness)
        try setValue(clamped, "inputClampResult", true)
        #expect(try readBack(clamped, as: Float.self, type: .Float, harness) == [0, 0.25, 1])

        let flat = StreamRemapNode(context: harness.context, strategy: PortType.Vector2)
        try set(flat, "inputA", [[3, 0.5]] as ContiguousArray<simd_float2>, harness)
        try setValue(flat, "inputInputMaximumValue", simd_float2(0, 1))
        try setValue(flat, "inputOutputMinimumValue", simd_float2(4, 4))
        try setValue(flat, "inputOutputMaximumValue", simd_float2(8, 8))
        #expect(try readBack(flat, as: simd_float2.self, type: .Vector2, harness) == [[4, 6]])
    }

    @Test("Stream Transform moves positions, turns directions and keeps normals perpendicular and unit length")
    func transformTests() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        // Scale x by 2, then move by (1, 2, 3).
        var matrix = simd_float4x4(diagonal: simd_float4(2, 1, 1, 1))
        matrix.columns.3 = simd_float4(1, 2, 3, 1)

        let position = StreamTransformNode(context: harness.context, strategy: PortType.Vector3)
        try set(position, "inputA", [[1, 1, 1]] as ContiguousArray<simd_float3>, harness)
        try setValue(position, "inputTransformMatrixValue", matrix)
        #expect(try readBack(position, as: simd_float3.self, type: .Vector3, harness) == [[3, 3, 4]])

        let direction = StreamTransformNode(context: harness.context, settings: StreamOperandSettings(strategy: PortType.Vector3.rawValue, sources: [:]))
        direction.operation = StreamTransformNode.direction
        try set(direction, "inputA", [[1, 1, 1]] as ContiguousArray<simd_float3>, harness)
        try setValue(direction, "inputTransformMatrixValue", matrix)
        #expect(try readBack(direction, as: simd_float3.self, type: .Vector3, harness) == [[2, 1, 1]])

        // A normal on the plane x = y stays perpendicular to it once x is stretched.
        let normal = StreamTransformNode(context: harness.context, settings: StreamOperandSettings(strategy: PortType.Vector3.rawValue, sources: [:]))
        normal.operation = StreamTransformNode.normal
        try set(normal, "inputA", [simd_normalize(simd_float3(1, -1, 0))] as ContiguousArray<simd_float3>, harness)
        try setValue(normal, "inputTransformMatrixValue", matrix)
        let result = try #require(try readBack(normal, as: simd_float3.self, type: .Vector3, harness)?.first)
        let tangent = simd_float3(2, 1, 0)
        #expect(abs(simd_dot(result, tangent)) < 1e-5)
        #expect(abs(simd_length(result) - 1) < 1e-5)

        let degenerate = StreamTransformNode(context: harness.context, settings: StreamOperandSettings(strategy: PortType.Vector3.rawValue, sources: [:]))
        degenerate.operation = StreamTransformNode.normal
        try set(degenerate, "inputA", [[0, 1, 0]] as ContiguousArray<simd_float3>, harness)
        try setValue(degenerate, "inputTransformMatrixValue", simd_float4x4(diagonal: simd_float4(1, 0, 1, 1)))
        #expect(try readBack(degenerate, as: simd_float3.self, type: .Vector3, harness) == [[0, 0, 0]])
    }

    // MARK: Clamp

    @Test("Stream Clamp keeps elements between the bounds, swaps reversed ones component by component, and warns about values")
    func clampTests() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let clamp = StreamClampNode(context: harness.context, strategy: PortType.Float)
        try set(clamp, "inputA", [-1, 0.5, 2] as ContiguousArray<Float>, harness)
        #expect(try readBack(clamp, as: Float.self, type: .Float, harness) == [0, 0.5, 1])
        #expect(clamp.deriveStatuses().isEmpty)

        // x reversed, y in order: both give the interval between them.
        let reversed = StreamClampNode(context: harness.context, strategy: PortType.Vector2)
        try set(reversed, "inputA", [[-5, -5], [5, 5], [1.5, 1.5]] as ContiguousArray<simd_float2>, harness)
        try setValue(reversed, "inputMinimumValue", simd_float2(2, 1))
        try setValue(reversed, "inputMaximumValue", simd_float2(1, 2))
        #expect(try readBack(reversed, as: simd_float2.self, type: .Vector2, harness) == [[1, 1], [2, 2], [1.5, 1.5]])
        #expect(reversed.deriveStatuses().contains { if case .warning = $0 { return true } else { return false } })

        // A bound from a stream can't be checked on the CPU: swapped, no warning.
        let streamed = StreamClampNode(context: harness.context, settings: StreamOperandSettings(strategy: PortType.Float.rawValue, sources: ["minimum": .stream]))
        try set(streamed, "inputA", [0, 3] as ContiguousArray<Float>, harness)
        try set(streamed, "inputMinimum", [2] as ContiguousArray<Float>, harness)
        try setValue(streamed, "inputMaximumValue", Float(1))
        #expect(try readBack(streamed, as: Float.self, type: .Float, harness) == [1, 2])
        #expect(streamed.deriveStatuses().isEmpty)
    }

    // MARK: Ramp

    @Test("Stream Ramp's every easing matches the tween nodes' curve on the CPU")
    func rampMatchesTweenEasings() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let fractions: ContiguousArray<Float> = [0, 0.1, 0.25, 0.44, 0.5, 0.56, 0.8, 1]
        for easing in Easing.allCases
        {
            let ramp = StreamRampNode(context: harness.context, settings: StreamOperandSettings(strategy: PortType.Float.rawValue, sources: [:]))
            ramp.operation = easing.title()
            try set(ramp, "inputFraction", fractions, harness)
            let result = try #require(try readBack(ramp, as: Float.self, type: .Float, harness))
            let expected = fractions.map { Float(easing.function(Double($0))) }
            #expect(result.count == expected.count)
            for (gpu, cpu) in zip(result, expected)
            {
                #expect(abs(gpu - cpu) < 1e-4, "\(easing.title()): \(gpu) against \(cpu)")
            }
        }
    }

    @Test("Stream Ramp eases every component, holds Fraction between 0 and 1, and takes streams for Start and End")
    func rampComponentsAndStreams() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let ramp = StreamRampNode(context: harness.context, settings: StreamOperandSettings(strategy: PortType.Vector2.rawValue, sources: [:]))
        ramp.operation = Easing.inQuad.title()
        try set(ramp, "inputFraction", [-1, 0.5, 2] as ContiguousArray<Float>, harness)
        try setValue(ramp, "inputStartValue", simd_float2(0, 10))
        try setValue(ramp, "inputEndValue", simd_float2(4, 2))
        // In Quad at 0.5 is 0.25.
        #expect(try readBack(ramp, as: simd_float2.self, type: .Vector2, harness) == [[0, 10], [1, 8], [4, 2]])

        let streamed = StreamRampNode(context: harness.context, settings: StreamOperandSettings(strategy: PortType.Float.rawValue, sources: ["start": .stream, "end": .stream]))
        streamed.operation = Easing.linear.title()
        try set(streamed, "inputFraction", [0.5, 0.5] as ContiguousArray<Float>, harness)
        try set(streamed, "inputStart", [0, 10] as ContiguousArray<Float>, harness)
        try set(streamed, "inputEnd", [2] as ContiguousArray<Float>, harness)
        #expect(try readBack(streamed, as: Float.self, type: .Float, harness) == [1, 6])
    }

    @Test("Changing Stream Ramp's element type puts Start and End back to 0 and 1")
    func rampTypeChangeResets() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let ramp = StreamRampNode(context: harness.context, strategy: PortType.Float)
        try setValue(ramp, "inputStartValue", Float(3))
        try setValue(ramp, "inputEndValue", Float(7))
        ramp.setStrategy(PortType.Vector3)
        #expect((ramp.findPort(named: "inputStartValue") as NodePort<simd_float3>?)?.value == simd_float3(0, 0, 0))
        #expect((ramp.findPort(named: "inputEndValue") as NodePort<simd_float3>?)?.value == simd_float3(1, 1, 1))
    }

    // MARK: Interpolate

    @Test("Stream Interpolate reads at fractions, nearest or linear, clamped or wrapped, and zeros from an empty source")
    func interpolateTests() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let linear = StreamInterpolateNode(context: harness.context, strategy: PortType.Float)
        try set(linear, "inputSource", [0, 10, 20] as ContiguousArray<Float>, harness)
        try set(linear, "inputPosition", [0, 0.25, 1, 2, -1] as ContiguousArray<Float>, harness)
        #expect(try readBack(linear, as: Float.self, type: .Float, harness) == [0, 5, 20, 20, 0])

        let nearestWrap = StreamInterpolateNode(context: harness.context, strategy: PortType.Float)
        nearestWrap.interpolation = .nearest
        nearestWrap.edge = .wrap
        try set(nearestWrap, "inputSource", [0, 10, 20, 30] as ContiguousArray<Float>, harness)
        try set(nearestWrap, "inputPosition", [0.25, 0.5, 1.25] as ContiguousArray<Float>, harness)
        #expect(try readBack(nearestWrap, as: Float.self, type: .Float, harness) == [10, 20, 10])

        let empty = StreamInterpolateNode(context: harness.context, strategy: PortType.Float)
        try set(empty, "inputSource", [] as ContiguousArray<Float>, harness)
        try set(empty, "inputPosition", [0, 0.5] as ContiguousArray<Float>, harness)
        #expect(try readBack(empty, as: Float.self, type: .Float, harness) == [0, 0])
    }

    @Test("Stream Interpolate with Position and no Source sends nothing and says so; with nothing wired it rests")
    func interpolateMissingSource() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let resting = StreamInterpolateNode(context: harness.context, strategy: PortType.Float)
        try harness.execute(resting)
        #expect(resting.deriveStatuses().isEmpty)

        let noSource = StreamInterpolateNode(context: harness.context, strategy: PortType.Float)
        try set(noSource, "inputPosition", [0, 0.5] as ContiguousArray<Float>, harness)
        try harness.execute(noSource)
        #expect((noSource.findPort(named: "outputStream") as NodePort<GPUStream<Float>>?)?.value == nil)
        #expect(noSource.deriveStatuses().contains { if case .warning = $0 { return true } else { return false } })
    }

    // MARK: Reduce, Scan, Bounds

    @Test("Stream Reduce sums, finds the least and greatest, and averages, across blocks")
    func reduceTests() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let values = ContiguousArray((0 ..< 5_000).map { Float($0 % 100) })
        for (operation, expected) in [(StreamReduceOperation.sum, Float(values.reduce(0, +))), (.minimum, 0), (.maximum, 99),
                                      (.average, values.reduce(0, +) / Float(values.count))]
        {
            let reduce = StreamReduceNode(context: harness.context, strategy: PortType.Float)
            reduce.operation = operation
            try set(reduce, "inputStream", values, harness)
            let result = try #require(try readBack(reduce, as: Float.self, type: .Float, harness))
            #expect(result.count == 1)
            #expect(abs((result.first ?? .nan) - expected) <= max(1, abs(expected)) * 1e-5, "\(operation)")
        }

        let ints = StreamReduceNode(context: harness.context, strategy: PortType.Int)
        ints.operation = .minimum
        try set(ints, "inputStream", [5, -3, 9] as ContiguousArray<Int>, harness)
        #expect(try readBack(ints, as: Int.self, type: .Int, harness) == [-3])
    }

    @Test("An empty stream sums to one zero and has no minimum")
    func reduceEmpty() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let sum = StreamReduceNode(context: harness.context, strategy: PortType.Vector3)
        try set(sum, "inputStream", [] as ContiguousArray<simd_float3>, harness)
        #expect(try readBack(sum, as: simd_float3.self, type: .Vector3, harness) == [[0, 0, 0]])

        let minimum = StreamReduceNode(context: harness.context, strategy: PortType.Vector3)
        minimum.operation = .minimum
        try set(minimum, "inputStream", [] as ContiguousArray<simd_float3>, harness)
        #expect(try readBack(minimum, as: simd_float3.self, type: .Vector3, harness) == [])
    }

    @Test("Stream Scan gives inclusive and exclusive running sums across blocks")
    func scanTests() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let values = ContiguousArray((0 ..< 3_000).map { $0 % 7 })
        var running = 0
        let inclusive = ContiguousArray(values.map { value -> Int in running += value; return running })

        let scan = StreamScanNode(context: harness.context, strategy: PortType.Int)
        try set(scan, "inputStream", values, harness)
        #expect(try readBack(scan, as: Int.self, type: .Int, harness) == inclusive)

        let exclusive = StreamScanNode(context: harness.context, strategy: PortType.Int)
        exclusive.mode = .exclusive
        try set(exclusive, "inputStream", values, harness)
        #expect(try readBack(exclusive, as: Int.self, type: .Int, harness) == [0] + inclusive.dropLast())
    }

    @Test("Stream Bounds gives the box's corners, center and size, and nothing for an empty stream")
    func boundsTests() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let positions: ContiguousArray<simd_float3> = [[1, -2, 3], [-1, 4, 0], [0, 0, 5]]
        for (outlet, expected) in [("outputMinimum", simd_float3(-1, -2, 0)), ("outputMaximum", simd_float3(1, 4, 5)),
                                   ("outputCenter", simd_float3(0, 1, 2.5)), ("outputSize", simd_float3(2, 6, 5))]
        {
            let bounds = StreamBoundsNode(context: harness.context)
            bounds.inputPositions.value = try stream(positions, harness)
            #expect(try readBack(bounds, outlet, as: simd_float3.self, type: .Vector3, harness) == [expected], "\(outlet)")
        }

        let empty = StreamBoundsNode(context: harness.context)
        empty.inputPositions.value = try stream([] as ContiguousArray<simd_float3>, harness)
        #expect(try readBack(empty, "outputCenter", as: simd_float3.self, type: .Vector3, harness) == [])
    }

    // MARK: GPU-written counts

    private static let compactValue = StreamKernelField(name: "value", elementType: .Float)

    /// Stream Compact keeping `values` where `keep` is true: a stream whose count a GPU pass writes.
    private func compacted(_ values: ContiguousArray<Float>, keep: ContiguousArray<Bool>, _ harness: GraphExecutionTestHarness) throws
        -> (node: StreamCompactNode, output: Fabric.Port)
    {
        let compact = StreamCompactNode(context: harness.context, settings: StreamListSettings(streams: [Self.compactValue]))
        try set(compact, StreamCompactNode.inputPrefix + "value." + Self.compactValue.elementTypeName, values, harness)
        compact.inputKeep.value = try stream(keep, harness)
        let output: Fabric.Port = try #require(compact.findPort(named: StreamCompactNode.outputPrefix + "value." + Self.compactValue.elementTypeName))
        return (compact, output)
    }

    @Test("Operand nodes, Reduce, Scan and Bounds follow a count a GPU pass wrote, zero included")
    func gpuWrittenCounts() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }

        /// `node` reading Stream Compact's kept elements of `values` on `inlet`, read back from Result.
        func afterCompact<Element: GPUStreamElement>(_ node: Node, inlet: String, values: ContiguousArray<Float>, keep: ContiguousArray<Bool>,
                                                     outlet: String = "outputStream", as element: Element.Type, type: PortType) throws -> ContiguousArray<Element>?
        {
            let (compact, kept) = try compacted(values, keep: keep, harness)
            let input: Fabric.Port = try #require(node.findPort(named: inlet))
            let result: Fabric.Port = try #require(node.findPort(named: outlet))
            return try readBack(result, nodes: [compact, node], as: element, type: type, harness, wiring: [(kept, input)])
        }

        let compare = StreamCompareNode(context: harness.context, strategy: PortType.Float)
        try setValue(compare, "inputBValue", Float(2))
        #expect(try afterCompact(compare, inlet: "inputA", values: [1, 2, 3, 4], keep: [true, false, true, false], as: Bool.self, type: .Bool) == [true, false])

        let sum = StreamReduceNode(context: harness.context, strategy: PortType.Float)
        #expect(try afterCompact(sum, inlet: "inputStream", values: [1, 2, 3, 4], keep: [true, false, true, false], as: Float.self, type: .Float) == [4])

        let scan = StreamScanNode(context: harness.context, strategy: PortType.Float)
        #expect(try afterCompact(scan, inlet: "inputStream", values: [1, 2, 3, 4], keep: [true, true, false, true], as: Float.self, type: .Float) == [1, 3, 7])

        // Nothing kept: a count of zero, written on the GPU.
        let emptyCompare = StreamCompareNode(context: harness.context, strategy: PortType.Float)
        #expect(try afterCompact(emptyCompare, inlet: "inputA", values: [1, 2], keep: [false, false], as: Bool.self, type: .Bool) == [])

        let emptySum = StreamReduceNode(context: harness.context, strategy: PortType.Float)
        #expect(try afterCompact(emptySum, inlet: "inputStream", values: [1, 2], keep: [false, false], as: Float.self, type: .Float) == [0])

        let emptyMinimum = StreamReduceNode(context: harness.context, strategy: PortType.Float)
        emptyMinimum.operation = .minimum
        #expect(try afterCompact(emptyMinimum, inlet: "inputStream", values: [1, 2], keep: [false, false], as: Float.self, type: .Float) == [])
    }

    @Test("Stream Bounds follows a count a GPU pass wrote, zero included")
    func boundsAfterGPUCount() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        for (keep, expected) in [([true, false, true], [simd_float3(1, 1, 1)]), ([false, false, false], [])] as [(ContiguousArray<Bool>, [simd_float3])]
        {
            let compact = StreamCompactNode(context: harness.context,
                                            settings: StreamListSettings(streams: [StreamKernelField(name: "position", elementType: .Vector3)]))
            let name = "position." + PortType.Vector3.rawValue
            try set(compact, StreamCompactNode.inputPrefix + name, [[0, 0, 0], [5, 5, 5], [2, 2, 2]] as ContiguousArray<simd_float3>, harness)
            compact.inputKeep.value = try stream(keep, harness)
            let kept: Fabric.Port = try #require(compact.findPort(named: StreamCompactNode.outputPrefix + name))
            let bounds = StreamBoundsNode(context: harness.context)
            #expect(try readBack(bounds.outputCenter, nodes: [compact, bounds], as: simd_float3.self, type: .Vector3, harness,
                                 wiring: [(kept, bounds.inputPositions)]) == ContiguousArray(expected))
        }
    }

    @Test("Against A's GPU-written count, a longer B sets the count on the GPU and A repeats its last element")
    func gpuCountLongestWins() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let (compact, kept) = try compacted([1, 2, 3, 4], keep: [true, false, true, false], harness)
        let compare = StreamCompareNode(context: harness.context, settings: StreamOperandSettings(strategy: PortType.Float.rawValue, sources: ["b": .stream]))
        compare.operation = StreamCompareNode.lessThan
        // Three elements against A's two live ones, 1 and 3: A reads 1, 3, 3.
        try set(compare, "inputB", [5, 5, 5] as ContiguousArray<Float>, harness)
        let compareA: Fabric.Port = try #require(compare.findPort(named: "inputA"))
        let result: Fabric.Port = try #require(compare.findPort(named: "outputStream"))
        #expect(try readBack(result, nodes: [compact, compare], as: Bool.self, type: .Bool, harness, wiring: [(kept, compareA)]) == [true, true, true])

        let (matchingCompact, matchingKept) = try compacted([1, 2, 3, 4], keep: [true, false, true, false], harness)
        let matching = StreamCompareNode(context: harness.context, settings: StreamOperandSettings(strategy: PortType.Float.rawValue, sources: ["b": .stream]))
        matching.operation = StreamCompareNode.lessThan
        try set(matching, "inputB", [2, 2] as ContiguousArray<Float>, harness)
        let matchingA: Fabric.Port = try #require(matching.findPort(named: "inputA"))
        let matchingResult: Fabric.Port = try #require(matching.findPort(named: "outputStream"))
        #expect(try readBack(matchingResult, nodes: [matchingCompact, matching], as: Bool.self, type: .Bool, harness,
                             wiring: [(matchingKept, matchingA)]) == [true, false])
    }

    // MARK: Operands

    @Test("A value operand and the same value as a one-element stream give the same result")
    func valueMatchesOneElementStream() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let values: ContiguousArray<simd_float3> = [[1, 2, 3], [-4, 5, 0.5]]

        let byValue = StreamMathNode(context: harness.context, settings: StreamOperandSettings(strategy: PortType.Vector3.rawValue, sources: [:]))
        byValue.mathOperation = .multiplyAdd
        try set(byValue, "inputA", values, harness)
        try setValue(byValue, "inputBValue", simd_float3(10, 10, 10))
        try setValue(byValue, "inputCValue", simd_float3(0.25, 0.5, 1))

        let byStream = StreamMathNode(context: harness.context, settings: StreamOperandSettings(strategy: PortType.Vector3.rawValue, sources: ["b": .stream, "c": .stream]))
        byStream.mathOperation = .multiplyAdd
        try set(byStream, "inputA", values, harness)
        try set(byStream, "inputB", [[10, 10, 10]] as ContiguousArray<simd_float3>, harness)
        try set(byStream, "inputC", [[0.25, 0.5, 1]] as ContiguousArray<simd_float3>, harness)

        let expected = try readBack(byValue, as: simd_float3.self, type: .Vector3, harness)
        #expect(expected?.count == 2)
        #expect(try readBack(byStream, as: simd_float3.self, type: .Vector3, harness) == expected)
    }

    @Test("Stream Blend blends Source toward Target, a stream by default, by a value or stream Blend Amount, extrapolating past 1")
    func blendTests() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let byValue = StreamBlendNode(context: harness.context, strategy: PortType.Float)
        try set(byValue, "inputSource", [0, 10, -4] as ContiguousArray<Float>, harness)
        try set(byValue, "inputTarget", [10, 20, 4] as ContiguousArray<Float>, harness)
        try setValue(byValue, "inputAmountValue", Float(0.25))
        #expect(try readBack(byValue, as: Float.self, type: .Float, harness) == [2.5, 12.5, -2])

        let byStream = StreamBlendNode(context: harness.context,
                                       settings: StreamOperandSettings(strategy: PortType.Float.rawValue, sources: ["amount": .stream]))
        try set(byStream, "inputSource", [0, 10] as ContiguousArray<Float>, harness)
        try set(byStream, "inputTarget", [10, 20] as ContiguousArray<Float>, harness)
        try set(byStream, "inputAmount", [0, 1.5] as ContiguousArray<Float>, harness)
        #expect(try readBack(byStream, as: Float.self, type: .Float, harness) == [0, 25])
    }

    @Test("Changing the operation keeps every port; changing a source or the element type keeps the ports that stay, their wires and values")
    func settingsKeepPortIdentity() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }

        let compare = StreamCompareNode(context: harness.context, strategy: PortType.Float)
        let portsBefore = compare.ports.map(\.id)
        let b: NodePort<Float> = try #require(compare.findPort(named: "inputBValue"))
        b.value = 4
        compare.operation = StreamCompareNode.equal
        #expect(compare.ports.map(\.id) == portsBefore)
        #expect((compare.findPort(named: "inputBValue") as NodePort<Float>?)?.value == 4)

        let math = StreamMathNode(context: harness.context, strategy: PortType.Float)
        let mathB: Fabric.Port = try #require(math.findPort(named: "inputBValue"))
        math.setSource(.stream, for: "c")
        #expect((math.findPort(named: "inputBValue") as Fabric.Port?)?.id == mathB.id)
        #expect((math.findPort(named: "inputC") as Fabric.Port?) != nil)
        #expect((math.findPort(named: "inputCValue") as Fabric.Port?) == nil)

        let graph = Graph(context: harness.context)
        let transform = StreamTransformNode(context: harness.context, strategy: PortType.Vector3)
        let upstream = ArrayToStreamNode(context: harness.context, strategy: PortType.Vector3)
        graph.addNode(transform)
        graph.addNode(upstream)
        let vectors: Fabric.Port = try #require(transform.findPort(named: "inputA"))
        graph.connect(upstream.port(named: "outputStream"), to: vectors)
        let transformPortsBefore = transform.ports.map(\.id)
        transform.operation = StreamTransformNode.normal
        #expect(transform.ports.map(\.id) == transformPortsBefore)
        #expect(!vectors.connectedPorts.isEmpty)
        transform.setStrategy(PortType.Vector4)
        #expect((transform.findPort(named: "inputA") as Fabric.Port?)?.portType == .Stream(elementType: .Vector4))
    }

    @Test("Operands read streams with an offset and an interleaved stride")
    func interleavedLayout() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        // Pairs of (ignored, value): the values are 1, 2, 3 at offset 4, stride 8.
        var interleaved: [Float] = [-9, 1, -9, 2, -9, 3]
        let buffer = try #require(harness.context.device.makeBuffer(bytes: &interleaved, length: interleaved.count * 4, options: .storageModeShared))
        let attribute = PublishedAttribute(adopting: buffer, layout: AttributeLayout(scalar: .float32, components: 1, byteOffset: 4, byteStride: 8), count: 3)

        let compare = StreamCompareNode(context: harness.context, settings: StreamOperandSettings(strategy: PortType.Float.rawValue, sources: ["b": .stream]))
        compare.operation = StreamCompareNode.greaterThan
        let a: NodePort<GPUStream<Float>> = try #require(compare.findPort(named: "inputA"))
        a.value = try GPUStream(attribute: attribute)
        try set(compare, "inputB", [1.5] as ContiguousArray<Float>, harness)
        #expect(try readBack(compare, as: Bool.self, type: .Bool, harness) == [false, true, true])

        let sum = StreamReduceNode(context: harness.context, strategy: PortType.Float)
        let input: NodePort<GPUStream<Float>> = try #require(sum.findPort(named: "inputStream"))
        input.value = try GPUStream(attribute: attribute)
        #expect(try readBack(sum, as: Float.self, type: .Float, harness) == [6])
    }

    // MARK: Transform

    @Test("Homogeneous keeps w undivided, and a Transform stream applies one matrix per vector")
    func homogeneousAndPerElementTransforms() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        var matrix = simd_float4x4(diagonal: simd_float4(2, 1, 1, 1))
        matrix.columns.3 = simd_float4(1, 2, 3, 1)

        let homogeneous = StreamTransformNode(context: harness.context, settings: StreamOperandSettings(strategy: PortType.Vector4.rawValue, sources: [:]))
        homogeneous.operation = StreamTransformNode.position
        try set(homogeneous, "inputA", [[1, 1, 1, 2]] as ContiguousArray<simd_float4>, harness)
        try setValue(homogeneous, "inputTransformMatrixValue", matrix)
        #expect(try readBack(homogeneous, as: simd_float4.self, type: .Vector4, harness) == [[4, 5, 7, 2]])

        // A perspective-like w row: Position stays affine, never divided.
        var projective = matrix_identity_float4x4
        projective.columns.2.w = 1
        let position = StreamTransformNode(context: harness.context, strategy: PortType.Vector3)
        try set(position, "inputA", [[1, 2, 3]] as ContiguousArray<simd_float3>, harness)
        try setValue(position, "inputTransformMatrixValue", projective)
        #expect(try readBack(position, as: simd_float3.self, type: .Vector3, harness) == [[1, 2, 3]])

        let perElement = StreamTransformNode(context: harness.context, settings: StreamOperandSettings(strategy: PortType.Vector3.rawValue, sources: ["transformMatrix": .stream]))
        perElement.operation = StreamTransformNode.position
        var moveX = matrix_identity_float4x4
        moveX.columns.3 = simd_float4(1, 0, 0, 1)
        var moveY = matrix_identity_float4x4
        moveY.columns.3 = simd_float4(0, 1, 0, 1)
        try set(perElement, "inputA", [[0, 0, 0], [0, 0, 0]] as ContiguousArray<simd_float3>, harness)
        try set(perElement, "inputTransformMatrix", [moveX, moveY] as ContiguousArray<simd_float4x4>, harness)
        #expect(try readBack(perElement, as: simd_float3.self, type: .Vector3, harness) == [[1, 0, 0], [0, 1, 0]])
    }

    // MARK: Interpolate curves

    @Test("Stream Interpolate reads one value Position as a one-element Result")
    func interpolateValuePosition() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let node = StreamInterpolateNode(context: harness.context,
                                         settings: StreamOperandSettings(strategy: PortType.Float.rawValue, sources: [StreamInterpolateNode.positionKey: .value]))
        #expect(node.findPort(named: "inputPosition") as Fabric.Port? == nil, "a value Position has no stream port")
        let position = try #require(node.findPort(named: "inputPositionValue") as ParameterPort<Float>?)
        position.value = 0.25
        try set(node, "inputSource", [0, 10, 20] as ContiguousArray<Float>, harness)
        #expect(try readBack(node, as: Float.self, type: .Float, harness) == [5])

        node.setPositionSource(.stream)
        #expect(node.findPort(named: "inputPositionValue") as Fabric.Port? == nil, "back to a stream Position")
        #expect(node.findPort(named: "inputPosition") as Fabric.Port? != nil)
    }

    @Test("Stream Interpolate curves: Cubic through every element, Tension, B-Spline near them, and Easing between them")
    func interpolateCurves() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        func expectClose(_ actual: ContiguousArray<Float>?, _ expected: [Float], _ comment: Comment)
        {
            let actual = actual ?? []
            #expect(actual.count == expected.count && zip(actual, expected).allSatisfy { abs($0 - $1) < 1e-4 }, comment)
        }

        // Through every element, and straight along evenly spaced ones.
        let cubic = StreamInterpolateNode(context: harness.context, strategy: PortType.Float)
        cubic.interpolation = .cubic
        try set(cubic, "inputSource", [0, 10, 20, 30] as ContiguousArray<Float>, harness)
        try set(cubic, "inputPosition", [0, 1.0 / 3.0, 2.0 / 3.0, 1, 0.5] as ContiguousArray<Float>, harness)
        expectClose(try readBack(cubic, as: Float.self, type: .Float, harness), [0, 10, 20, 30, 15], "Cubic passes through each element")

        // Tension 0 is Catmull-Rom; 1 eases out of and into each element.
        let catmullRom = StreamInterpolateNode(context: harness.context, strategy: PortType.Float)
        catmullRom.interpolation = .cubic
        try set(catmullRom, "inputSource", [0, 10] as ContiguousArray<Float>, harness)
        try set(catmullRom, "inputPosition", [0.25] as ContiguousArray<Float>, harness)
        expectClose(try readBack(catmullRom, as: Float.self, type: .Float, harness), [2.03125], "Catmull-Rom at a quarter")

        let tense = StreamInterpolateNode(context: harness.context, strategy: PortType.Float)
        tense.interpolation = .cubic
        tense.tension = 1
        try set(tense, "inputSource", [0, 10] as ContiguousArray<Float>, harness)
        try set(tense, "inputPosition", [0.25] as ContiguousArray<Float>, harness)
        expectClose(try readBack(tense, as: Float.self, type: .Float, harness), [1.5625], "Tension 1 is smoothstep between elements")

        // Near, not through: a peak is pulled down by its neighbours.
        let bSpline = StreamInterpolateNode(context: harness.context, strategy: PortType.Float)
        bSpline.interpolation = .bSpline
        try set(bSpline, "inputSource", [0, 6, 0] as ContiguousArray<Float>, harness)
        try set(bSpline, "inputPosition", [0.5] as ContiguousArray<Float>, harness)
        expectClose(try readBack(bSpline, as: Float.self, type: .Float, harness), [4], "B-Spline at the peak")

        // Easing reshapes the way between two elements.
        let eased = StreamInterpolateNode(context: harness.context, strategy: PortType.Float)
        eased.easing = .smoothstep
        try set(eased, "inputSource", [0, 10] as ContiguousArray<Float>, harness)
        try set(eased, "inputPosition", [0, 0.25, 1] as ContiguousArray<Float>, harness)
        expectClose(try readBack(eased, as: Float.self, type: .Float, harness), [0, 1.5625, 10], "Smoothstep easing between elements")
    }

    // MARK: Interpolate wrap

    @Test("Wrap repeats Source at negative positions and past 1, and 1 lands back on the first element")
    func interpolateWrapsNegative() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let wrap = StreamInterpolateNode(context: harness.context, strategy: PortType.Float)
        wrap.interpolation = .nearest
        wrap.edge = .wrap
        try set(wrap, "inputSource", [0, 10, 20, 30] as ContiguousArray<Float>, harness)
        try set(wrap, "inputPosition", [1, -0.25, -1, 2.5] as ContiguousArray<Float>, harness)
        #expect(try readBack(wrap, as: Float.self, type: .Float, harness) == [0, 30, 0, 20])

        let linear = StreamInterpolateNode(context: harness.context, strategy: PortType.Float)
        linear.edge = .wrap
        try set(linear, "inputSource", [0, 10, 20, 30] as ContiguousArray<Float>, harness)
        // Between the last element and the first.
        try set(linear, "inputPosition", [0.875, -0.125] as ContiguousArray<Float>, harness)
        #expect(try readBack(linear, as: Float.self, type: .Float, harness) == [15, 15])
    }

    // MARK: Iterator

    /// Sends a different Float stream on each Iterator iteration.
    private final class IteratedStream: Node
    {
        override class var name: String { "Iterated Stream" }
        override class var nodeType: Node.NodeType { .Debug }
        override class var nodeExecutionMode: Node.ExecutionMode { .Provider }
        override class var nodeTimeMode: Node.TimeMode { .None }
        override class var nodeDescription: String { "Supplies a distinct stream for each iteration" }
        override class func registerPorts(context: Context) -> [(name: String, port: Fabric.Port)]
        {
            super.registerPorts(context: context) + [("output", NodePort<GPUStream<Float>>(name: "Stream", kind: .Outlet))]
        }
        var output: NodePort<GPUStream<Float>> { port(named: "output") }
        var streams: [GPUStream<Float>] = []
        override func execute(renderer: GraphRenderer, executionInfo: GraphExecutionInfo,
                              renderPassDescriptor: MTLRenderPassDescriptor, commandBuffer: MTLCommandBuffer) throws
        {
            output.send(streams[executionInfo.iterationInfo?.currentIteration ?? 0], force: true)
        }
    }

    /// Records each value it sees.
    private final class RecordingConsumer: Node
    {
        override class var name: String { "Recording Consumer" }
        override class var nodeType: Node.NodeType { .Debug }
        override class var nodeExecutionMode: Node.ExecutionMode { .Consumer }
        override class var nodeTimeMode: Node.TimeMode { .None }
        override class var nodeDescription: String { "Records values for tests" }
        override class func registerPorts(context: Context) -> [(name: String, port: Fabric.Port)]
        {
            super.registerPorts(context: context) + [("input", NodePort<PortValue>(name: "Value", kind: .Inlet))]
        }
        var input: NodePort<PortValue> { port(named: "input") }
        var recorded: [PortValue?] = []
        override func execute(renderer: GraphRenderer, executionInfo: GraphExecutionInfo,
                              renderPassDescriptor: MTLRenderPassDescriptor, commandBuffer: MTLCommandBuffer) throws
        {
            recorded.append(input.value)
        }
    }

    @Test("Each Iterator iteration keeps its own Compare, Reduce and Scan results, read back after the frame")
    func iteratorKeepsEachIteration() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let iterations = (0 ..< 3).map { iteration in ContiguousArray<Float>([Float(iteration), Float(iteration) + 1, 2]) }

        func run(_ makeNode: () -> Node, outputType: PortType) throws -> [PortValue?]
        {
            let graph = Graph(context: harness.context)
            let iterator = IteratorNode(context: harness.context)
            iterator.inputIteratonCount.value = 3
            let source = IteratedStream(context: harness.context)
            source.streams = try iterations.map { try stream($0, harness) }
            let node = makeNode()
            let readback = StreamToArrayNode(context: harness.context, strategy: outputType)
            readback.executionPolicy = .asynchronous
            let consumer = RecordingConsumer(context: harness.context)
            for each in [source, node, readback, consumer] as [Node] { iterator.subGraph.addNode(each) }
            let input: Fabric.Port = try #require(node.findPort(named: node is StreamOperandNode ? "inputA" : "inputStream"))
            iterator.subGraph.connect(source.output, to: input)
            iterator.subGraph.connect(try #require(node.findPort(named: "outputStream") as Fabric.Port?), to: readback.port(named: "inputStream"))
            iterator.subGraph.connect(readback.port(named: "outputArray"), to: consumer.input)
            graph.addNode(iterator)

            let renderer = harness.graphRenderer(for: graph)
            try renderer.startExecution()
            defer { try? renderer.stopExecution() }
            for frame in 0 ... 1
            {
                let commands = try #require(renderer.makeCommandBuffer())
                try renderer.execute(graph: graph, executionInfo: harness.makeExecutionInfo(frameNumber: frame),
                                     renderPassDescriptor: MTLRenderPassDescriptor(), commandBuffer: commands)
                commands.commit()
                commands.waitUntilCompleted()
            }
            // Deferred: the second frame delivers the first frame's three iterations.
            return Array(consumer.recorded.suffix(3))
        }

        let compared = try run({
            let compare = StreamCompareNode(context: harness.context, strategy: PortType.Float)
            (compare.findPort(named: "inputBValue") as NodePort<Float>?)?.value = 1.5
            return compare
        }, outputType: .Bool)
        #expect(compared == iterations.map { ContiguousArray($0.map { $0 < 1.5 }).toPortValue() })

        let sums = try run({ StreamReduceNode(context: harness.context, strategy: PortType.Float) }, outputType: .Float)
        #expect(sums == iterations.map { ContiguousArray<Float>([$0.reduce(0, +)]).toPortValue() })

        let scans = try run({ StreamScanNode(context: harness.context, strategy: PortType.Float) }, outputType: .Float)
        #expect(scans == iterations.map { values -> PortValue? in
            var running: Float = 0
            return ContiguousArray(values.map { running += $0; return running }).toPortValue()
        })
    }
}
