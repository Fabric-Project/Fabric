import Testing
import Foundation
import Metal
import simd
@testable import Fabric
import Satin

@Suite("Stream Pairwise Distance", .serialized)
struct PairwiseDistanceStreamTests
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

    /// The distances `node` computes after one frame, read back through Stream to Array.
    private func distances(_ node: StreamPairwiseDistanceNode, metric: NumericDistanceMetric, in graph: Graph,
                           _ harness: GraphExecutionTestHarness) throws -> ContiguousArray<Float>?
    {
        node.inputMetric.value = metric.rawValue
        let readback = StreamToArrayNode(context: harness.context, strategy: PortType.Float)
        readback.executionPolicy = .synchronous
        let consumer = PullingConsumer(context: harness.context)
        graph.addNode(readback)
        graph.addNode(consumer)
        graph.connect(node.outputDistances, to: readback.port(named: "inputStream"))
        graph.connect(readback.port(named: "outputArray"), to: consumer.input)

        let renderer = harness.graphRenderer(for: graph)
        try renderer.startExecution()
        defer { try? renderer.stopExecution() }
        let commands = try #require(renderer.makeCommandBuffer())
        try renderer.execute(graph: graph, executionInfo: harness.makeExecutionInfo(frameNumber: 0),
                             renderPassDescriptor: MTLRenderPassDescriptor(), commandBuffer: commands)
        commands.commit()
        commands.waitUntilCompleted()
        return (readback.findPort(named: "outputArray") as NodePort<ContiguousArray<Float>>?)?.value
    }

    private func close(_ a: ContiguousArray<Float>?, _ b: [Float]) -> Bool
    {
        guard let a, a.count == b.count else { return false }
        return zip(a, b).allSatisfy { abs($0 - $1) < 1e-5 }
    }

    @Test("Each metric matches Pairwise Distance Array's, per element", arguments: ["Euclidean", "Manhattan", "Cosine"])
    func metricsMatch(metricName: String) throws
    {
        let metric = try #require(NumericDistanceMetric(rawValue: metricName))
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let a: [simd_float3] = [[1, 0, 0], [1, 2, 2], [0, 0, 0]]
        let b: [simd_float3] = [[0, 1, 0], [-1, 2, 0], [3, 4, 0]]
        let graph = Graph(context: harness.context)
        let node = StreamPairwiseDistanceNode(context: harness.context, strategy: PortType.Vector3)
        graph.addNode(node)
        try #require(node.findPort(named: "inputA") as NodePort<GPUStream<simd_float3>>?).value = try stream(ContiguousArray(a), harness)
        try #require(node.findPort(named: "inputB") as NodePort<GPUStream<simd_float3>>?).value = try stream(ContiguousArray(b), harness)

        let expected = zip(a, b).map { a, b -> Float in
            switch metric
            {
            case .euclidean: return simd_distance(a, b)
            case .manhattan: return simd_reduce_add(simd_abs(a - b))
            case .cosine:
                let lengths = simd_length(a) * simd_length(b)
                return lengths > 0 ? 1 - simd_dot(a, b) / lengths : 0
            }
        }
        #expect(close(try distances(node, metric: metric, in: graph, harness), expected))
        #expect(node.deriveStatuses().isEmpty)
    }

    @Test("Floats measure too, and a one-element B is a distance to one value")
    func floatsAndOneElement() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let graph = Graph(context: harness.context)
        let node = StreamPairwiseDistanceNode(context: harness.context, strategy: PortType.Float)
        graph.addNode(node)
        try #require(node.findPort(named: "inputA") as NodePort<GPUStream<Float>>?).value = try stream(ContiguousArray<Float>([1, -2, 5]), harness)
        try #require(node.findPort(named: "inputB") as NodePort<GPUStream<Float>>?).value = try stream(ContiguousArray<Float>([2]), harness)
        #expect(close(try distances(node, metric: .euclidean, in: graph, harness), [1, 4, 3]))
    }

    @Test("A one-element A applies to every element of B, as a one-element B does to A")
    func oneElementA() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let graph = Graph(context: harness.context)
        let node = StreamPairwiseDistanceNode(context: harness.context, strategy: PortType.Float)
        graph.addNode(node)
        try #require(node.findPort(named: "inputA") as NodePort<GPUStream<Float>>?).value = try stream(ContiguousArray<Float>([2]), harness)
        try #require(node.findPort(named: "inputB") as NodePort<GPUStream<Float>>?).value = try stream(ContiguousArray<Float>([1, -2, 5]), harness)
        #expect(close(try distances(node, metric: .euclidean, in: graph, harness), [1, 4, 3]))
        #expect(node.deriveStatuses().isEmpty)
    }

    @Test("A shorter B repeats its last element, with a warning")
    func shorterRepeatsLast() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let graph = Graph(context: harness.context)
        let node = StreamPairwiseDistanceNode(context: harness.context, strategy: PortType.Float)
        graph.addNode(node)
        try #require(node.findPort(named: "inputA") as NodePort<GPUStream<Float>>?).value = try stream(ContiguousArray<Float>([1, 2, 3]), harness)
        try #require(node.findPort(named: "inputB") as NodePort<GPUStream<Float>>?).value = try stream(ContiguousArray<Float>([1, 2]), harness)
        #expect(close(try distances(node, metric: .euclidean, in: graph, harness), [0, 0, 1]))
        #expect(node.deriveStatuses().contains { if case .warning = $0 { return true } else { return false } })
    }
}
