import Testing
import Foundation
import Metal
import simd
@testable import Fabric
import Satin

@Suite("Compose and Stream Vector Decompose, Stream Count and Points Count", .serialized)
struct VectorStreamAndCountTests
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

    private func pull(_ outlet: Fabric.Port, in graph: Graph, _ harness: GraphExecutionTestHarness)
    {
        let consumer = PullingConsumer(context: harness.context)
        graph.addNode(consumer)
        graph.connect(outlet, to: consumer.input)
    }

    private func readback(_ outlet: Fabric.Port, type: PortType, in graph: Graph, _ harness: GraphExecutionTestHarness) -> StreamToArrayNode
    {
        let readback = StreamToArrayNode(context: harness.context, strategy: type)
        readback.executionPolicy = .synchronous
        graph.addNode(readback)
        graph.connect(outlet, to: readback.port(named: "inputStream"))
        pull(readback.port(named: "outputArray"), in: graph, harness)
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

    private func floatInput(_ node: Node, _ name: String) throws -> NodePort<GPUStream<Float>>
    {
        try #require(node.findPort(named: name) as NodePort<GPUStream<Float>>?)
    }

    @Test("Stream Vector Compose builds vectors from components, an unwired one 0 and a single element applying to all")
    func composeVectors() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let graph = Graph(context: harness.context)
        let compose = StreamVectorComposeNode(context: harness.context, strategy: PortType.Vector3)
        #expect(compose.ports.map(\.name) == ["X", "Y", "Z", "Vectors"])
        graph.addNode(compose)
        try floatInput(compose, "inputX").value = try stream(ContiguousArray<Float>([1, 2, 3]), harness)
        try floatInput(compose, "inputZ").value = try stream(ContiguousArray<Float>([9]), harness)
        let vectors = readback(compose.port(named: "outputStream"), type: .Vector3, in: graph, harness)
        try runFrame(graph, harness)
        #expect(values(vectors, as: simd_float3.self) == [[1, 0, 9], [2, 0, 9], [3, 0, 9]])
        #expect(compose.deriveStatuses().isEmpty)
    }

    @Test("Stream Vector Decompose gives each component back as its own stream")
    func decomposeVectors() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let graph = Graph(context: harness.context)
        let decompose = StreamVectorDecomposeNode(context: harness.context, strategy: PortType.Vector4)
        #expect(decompose.ports.map(\.name) == ["Vectors", "X", "Y", "Z", "W"])
        graph.addNode(decompose)
        try #require(decompose.findPort(named: "inputStream") as NodePort<GPUStream<simd_float4>>?).value =
            try stream(ContiguousArray<simd_float4>([[1, 2, 3, 4], [5, 6, 7, 8]]), harness)
        let x = readback(decompose.port(named: "outputX"), type: .Float, in: graph, harness)
        let w = readback(decompose.port(named: "outputW"), type: .Float, in: graph, harness)
        try runFrame(graph, harness)
        #expect(values(x, as: Float.self) == [1, 5])
        #expect(values(w, as: Float.self) == [4, 8])
    }

    @Test("Stream Count sends the count and capacity, reading a GPU-written count back")
    func streamCount() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let known = StreamCountNode(context: harness.context, strategy: PortType.Float)
        known.executionPolicy = .synchronous
        try floatInput(known, "inputStream").value = try stream(ContiguousArray<Float>([1, 2, 3]), harness)
        try harness.execute(known)
        #expect(known.outputCount.value == 3)
        #expect(known.outputCapacity.value == 3)

        let graph = Graph(context: harness.context)
        let counted = StreamCountNode(context: harness.context, strategy: PortType.Float)
        counted.executionPolicy = .synchronous
        graph.addNode(counted)
        let arguments = try #require(harness.context.device.makeBuffer(length: DrawArguments.recordLength, options: .storageModeShared))
        arguments.contents().storeBytes(of: UInt32(2), as: UInt32.self)
        let values = try Float.publishStream(ContiguousArray<Float>([1, 2, 3, 4]), allocator: harness.context.gpuAllocator).attribute
        try floatInput(counted, "inputStream").value = try GPUStream(attribute: values,
                                                                     count: .gpu(try DrawArguments(buffer: arguments, offset: 0), capacity: 4))
        pull(counted.outputCount, in: graph, harness)
        pull(counted.outputCapacity, in: graph, harness)
        try runFrame(graph, harness)
        #expect(counted.outputCount.value == 2, "Same Frame waits for the GPU's count")
        #expect(counted.outputCapacity.value == 4)
        #expect(counted.deriveStatuses().count == 1, "and says it waits")
    }

    @Test("Points Count sends the points' count and capacity")
    func pointsCount() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let node = PointsCountNode(context: harness.context)
        node.executionPolicy = .synchronous
        node.inputPoints.value = try Satin.Points(positions: [[0, 0, 0], [1, 0, 0]], allocator: harness.context.gpuAllocator)
        try harness.execute(node)
        #expect(node.outputCount.value == 2)
        #expect(node.outputCapacity.value == 2)
        #expect(node.deriveStatuses().isEmpty)
    }
}
