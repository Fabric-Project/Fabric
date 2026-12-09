import Testing
import Foundation
import Metal
import simd
@testable import Fabric
import Satin

@Suite("Compose and Stream Transform Decompose", .serialized)
struct TransformStreamTests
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

    /// A Stream to Array reading `outlet`, pulled when the graph runs.
    private func readback(_ outlet: Fabric.Port, type: PortType, in graph: Graph, _ harness: GraphExecutionTestHarness) -> StreamToArrayNode
    {
        let readback = StreamToArrayNode(context: harness.context, strategy: type)
        readback.executionPolicy = .synchronous
        let consumer = PullingConsumer(context: harness.context)
        graph.addNode(readback)
        graph.addNode(consumer)
        graph.connect(outlet, to: readback.port(named: "inputStream"))
        graph.connect(readback.port(named: "outputArray"), to: consumer.input)
        return readback
    }

    private func values<Element: GPUStreamElement>(_ readback: StreamToArrayNode, as _: Element.Type) -> ContiguousArray<Element>?
    {
        (readback.findPort(named: "outputArray") as NodePort<ContiguousArray<Element>>?)?.value
    }

    private func runFrame(_ graph: Graph, _ harness: GraphExecutionTestHarness) throws
    {
        let renderer = harness.graphRenderer(for: graph)
        try renderer.startExecution()
        defer { try? renderer.stopExecution() }
        let commands = try #require(renderer.makeCommandBuffer())
        try renderer.execute(graph: graph, executionInfo: harness.makeExecutionInfo(frameNumber: 0),
                             renderPassDescriptor: MTLRenderPassDescriptor(), commandBuffer: commands)
        commands.commit()
        commands.waitUntilCompleted()
        #expect(commands.status == .completed)
    }

    private func stream<Element: GPUStreamElement>(_ values: ContiguousArray<Element>, _ harness: GraphExecutionTestHarness) throws -> GPUStream<Element>
    {
        try GPUStream(attribute: try Element.publishStream(values, allocator: harness.context.gpuAllocator).attribute)
    }

    private func close(_ a: simd_float4x4, _ b: simd_float4x4) -> Bool
    {
        (0 ..< 4).allSatisfy { simd_distance(a[$0], b[$0]) < 1e-4 }
    }

    private let positions: ContiguousArray<simd_float3> = [[1, 2, 3], [-4, 0, 0.5]]
    private let rotations: ContiguousArray<simd_quatf> = [simd_quatf(angle: 0.7, axis: simd_normalize([0, 1, 0])),
                                                          simd_quatf(angle: 2.9, axis: simd_normalize([1, 1, -0.3]))]
    private let scales: ContiguousArray<simd_float3> = [[1, 2, 3], [0.5, 0.5, 4]]

    /// What Fabric's transforms make: scale, then rotate, then move.
    private func expected(_ index: Int) -> simd_float4x4
    {
        var translation = matrix_identity_float4x4
        translation.columns.3 = simd_float4(positions[index], 1)
        return translation * simd_float4x4(rotations[index]) * simd_float4x4(diagonal: simd_float4(scales[index], 1))
    }

    @Test("Stream Transform Compose scales, then rotates, then moves, as simd does")
    func composeMatchesSimd() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 64, renderHeight: 64) else { return }
        let graph = Graph(context: harness.context)
        let compose = StreamTransformComposeNode(context: harness.context)
        graph.addNode(compose)
        compose.inputPositions.value = try stream(positions, harness)
        compose.inputRotations.value = try stream(ContiguousArray(rotations.map(\.vector)), harness)
        compose.inputScales.value = try stream(scales, harness)
        let transforms = readback(compose.outputTransforms, type: .Transform, in: graph, harness)
        try runFrame(graph, harness)

        let made = try #require(values(transforms, as: simd_float4x4.self))
        #expect(made.count == 2)
        #expect(close(made[0], expected(0)) && close(made[1], expected(1)))
        #expect(compose.deriveStatuses().isEmpty)
    }

    @Test("Unwired inputs are none, and one element applies to every one")
    func defaultsAndSingleElements() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 64, renderHeight: 64) else { return }
        let graph = Graph(context: harness.context)
        let compose = StreamTransformComposeNode(context: harness.context)
        graph.addNode(compose)
        compose.inputPositions.value = try stream(positions, harness)
        compose.inputScales.value = try stream(ContiguousArray<simd_float3>([[2, 2, 2]]), harness)
        let transforms = readback(compose.outputTransforms, type: .Transform, in: graph, harness)
        try runFrame(graph, harness)

        let made = try #require(values(transforms, as: simd_float4x4.self))
        var first = simd_float4x4(diagonal: simd_float4(2, 2, 2, 1))
        first.columns.3 = simd_float4(positions[0], 1)
        #expect(close(made[0], first))
        #expect(made[1].columns.3 == simd_float4(positions[1], 1))
    }

    @Test("The longest input sets the count; a shorter one repeats its last element, with a warning")
    func shorterInputRepeatsLast() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 64, renderHeight: 64) else { return }
        let compose = StreamTransformComposeNode(context: harness.context)
        compose.inputPositions.value = try stream(positions, harness)
        compose.inputScales.value = try stream(ContiguousArray<simd_float3>([[1, 1, 1], [1, 1, 1], [1, 1, 1]]), harness)
        try compose.enableExecution(renderer: harness.renderer)
        try harness.execute(compose)
        #expect(compose.outputTransforms.value?.count == .known(3))
        #expect(compose.deriveStatuses().contains { if case .warning = $0 { return true } else { return false } })
    }

    @Test("A one-element first input applies to every element of a longer later one")
    func oneElementFirstInputApplies() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 64, renderHeight: 64) else { return }
        let compose = StreamTransformComposeNode(context: harness.context)
        compose.inputPositions.value = try stream(ContiguousArray<simd_float3>([[1, 2, 3]]), harness)
        compose.inputScales.value = try stream(ContiguousArray<simd_float3>([[2, 2, 2], [3, 3, 3]]), harness)
        try compose.enableExecution(renderer: harness.renderer)
        try harness.execute(compose)
        #expect(compose.deriveStatuses().isEmpty)
        #expect(compose.outputTransforms.value?.count == .known(2))
    }

    @Test("Stream Transform Decompose gives back the positions, rotations and scales Stream Transform Compose was given")
    func decomposeInvertsCompose() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 64, renderHeight: 64) else { return }
        let graph = Graph(context: harness.context)
        let decompose = StreamTransformDecomposeNode(context: harness.context)
        graph.addNode(decompose)
        decompose.inputTransforms.value = try stream(ContiguousArray([expected(0), expected(1)]), harness)
        let positionsBack = readback(decompose.outputPositions, type: .Vector3, in: graph, harness)
        let rotationsBack = readback(decompose.outputRotations, type: .Vector4, in: graph, harness)
        let scalesBack = readback(decompose.outputScales, type: .Vector3, in: graph, harness)
        try runFrame(graph, harness)

        let p = try #require(values(positionsBack, as: simd_float3.self))
        let r = try #require(values(rotationsBack, as: simd_float4.self))
        let s = try #require(values(scalesBack, as: simd_float3.self))
        for index in 0 ..< 2
        {
            #expect(simd_distance(p[index], positions[index]) < 1e-4)
            #expect(simd_distance(s[index], scales[index]) < 1e-4)
            // q and -q are the same rotation.
            let original = rotations[index].vector
            #expect(min(simd_distance(r[index], original), simd_distance(r[index], -original)) < 1e-3)
        }
    }
}
