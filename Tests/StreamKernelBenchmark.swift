import Foundation
import Metal
import Satin
import simd
import XCTest
@testable import Fabric

/// Stream operand nodes' two costs, for comparing kernel changes in one run (Release:
/// `swift test -c release -Xswiftc -enable-testing --filter StreamKernelBenchmark`):
/// - GPU: the median GPU milliseconds of one dispatch on `elementCount` Vector4 elements, with the
///   bytes it moves and the bandwidth that gives.
/// - Compile: the CPU milliseconds of `startExecution`, which enables every node and so compiles
///   each one's kernel, for one node and for many.
final class StreamKernelBenchmark: XCTestCase
{
    private static let elementCount = 4_000_000
    private static let warmupFrames = 10
    private static let measuredFrames = 100
    private static let manyNodeCount = 50

    /// Pulls its input so the node wired to it runs; does nothing with it.
    private final class PullingConsumer: Node
    {
        override class var name: String { "Benchmark Consumer" }
        override class var nodeType: Node.NodeType { .Debug }
        override class var nodeExecutionMode: Node.ExecutionMode { .Consumer }
        override class var nodeTimeMode: Node.TimeMode { .None }
        override class var nodeDescription: String { "Pulls a stream for benchmarks" }
        override class func registerPorts() -> [(name: String, port: Fabric.Port)]
        {
            super.registerPorts() + [("input", NodePort<PortValue>(name: "Value", kind: .Inlet))]
        }
        var input: NodePort<PortValue> { port(named: "input") }
    }

    // MARK: GPU

    func testGPUAddValue() throws
    {
        try measureGPUVector4(label: "Add, B value", operation: .add, bIsStream: false)
    }

    func testGPUAddStream() throws
    {
        try measureGPUVector4(label: "Add, B stream", operation: .add, bIsStream: true)
    }

    func testGPUMultiplyAddValue() throws
    {
        try measureGPUVector4(label: "Multiply Add, B value", operation: .multiplyAdd, bIsStream: false)
    }

    func testGPUMultiplyAddStream() throws
    {
        try measureGPUVector4(label: "Multiply Add, B stream", operation: .multiplyAdd, bIsStream: true)
    }

    /// Vector3 streams are stored 12 bytes apart and Result 16, so this checks the packed float3 reads.
    func testGPUVector3MultiplyAddStream() throws
    {
        let valuesA = ContiguousArray((0 ..< Self.elementCount).map { simd_float3(repeating: Float($0 % 1024)) })
        let valuesB = ContiguousArray((0 ..< Self.elementCount).map { simd_float3(repeating: Float($0 % 7)) })
        try measureGPU(label: "Vector3 Multiply Add, B stream", elementType: .Vector3, operation: .multiplyAdd, bIsStream: true,
                       valuesA: valuesA, valuesB: valuesB, bValue: .Vector3(simd_float3(repeating: 2)), cValue: .Vector3(simd_float3(repeating: 3)))
    }

    // MARK: Compile

    /// One node: what opening a graph or changing a setting costs per Stream Math node.
    func testCompileOneNode() throws
    {
        try measureCompile(label: "1 node, Vector4", nodeCount: 1, elementTypes: [.Vector4])
    }

    /// Many nodes of one element type: identical kernel sources.
    func testCompileManyNodesOneType() throws
    {
        try measureCompile(label: "\(Self.manyNodeCount) nodes, Vector4", nodeCount: Self.manyNodeCount, elementTypes: [.Vector4])
    }

    /// Many nodes across every element type: four kernel sources.
    func testCompileManyNodesMixedTypes() throws
    {
        try measureCompile(label: "\(Self.manyNodeCount) nodes, Float to Vector4", nodeCount: Self.manyNodeCount,
                           elementTypes: [.Float, .Vector2, .Vector3, .Vector4])
    }

    /// Stream Ramp has a kernel per easing and stream format: the most pipelines of any operand node.
    func testCompileRampOneNode() throws
    {
        try measureCompile(label: "1 Stream Ramp, Vector4", nodeCount: 1, elementTypes: [.Vector4], kind: .ramp)
    }

    // MARK: Helpers

    private func executionInfo(frame: Int) -> GraphExecutionInfo
    {
        let time = TimeInterval(frame)
        return GraphExecutionInfo(timing: GraphExecutionTiming(time: time, deltaTime: 0, displayTime: time, systemTime: time,
                                                               hostMediaTime: time, frameNumber: frame),
                                  iterationInfo: nil, eventInfo: nil)
    }

    private func makeStream(_ values: ContiguousArray<simd_float4>, context: Context) throws -> GPUStream<simd_float4>
    {
        try GPUStream<simd_float4>(attribute: try simd_float4.publishStream(values, allocator: context.gpuAllocator).attribute)
    }

    /// The operand node a compile case measures.
    private enum NodeKind
    {
        case math
        case ramp
    }

    /// An operand node of `elementType` added to `graph` and wired to a consumer, so it starts.
    private func addOperandNode(to graph: Graph, context: Context, kind: NodeKind, elementType: PortType,
                                sources: [String: StreamOperandSource]) -> StreamOperandNode
    {
        let settings = StreamOperandSettings(strategy: elementType.rawValue, sources: sources)
        let node: StreamOperandNode
        switch kind
        {
        case .math: node = StreamMathNode(context: context, settings: settings)
        case .ramp: node = StreamRampNode(context: context, settings: settings)
        }
        let consumer = PullingConsumer(context: context)
        graph.addNode(node)
        graph.addNode(consumer)
        graph.connect(node.port(named: "outputStream"), to: consumer.input)
        return node
    }

    private static func milliseconds(_ value: Double, digits: Int) -> String
    {
        value.formatted(.number.precision(.fractionLength(digits)))
    }

    private func measureGPUVector4(label: String, operation: StreamMathOperation, bIsStream: Bool) throws
    {
        let valuesA = ContiguousArray((0 ..< Self.elementCount).map { simd_float4(repeating: Float($0 % 1024)) })
        let valuesB = ContiguousArray((0 ..< Self.elementCount).map { simd_float4(repeating: Float($0 % 7)) })
        try measureGPU(label: "Vector4 " + label, elementType: .Vector4, operation: operation, bIsStream: bIsStream,
                       valuesA: valuesA, valuesB: valuesB, bValue: .Vector4(simd_float4(repeating: 2)), cValue: .Vector4(simd_float4(repeating: 3)))
    }

    /// Stream Math on `valuesA`, A re-sent every frame so the node executes. A B stream has its own
    /// buffer, so its reads are not served from A's cache lines.
    private func measureGPU<Element: GPUStreamElement>(label: String, elementType: PortType, operation: StreamMathOperation, bIsStream: Bool,
                                                       valuesA: ContiguousArray<Element>, valuesB: ContiguousArray<Element>,
                                                       bValue: PortValue, cValue: PortValue) throws
    {
        try XCTSkipUnless(MTLCreateSystemDefaultDevice() != nil, "Metal is unavailable.")
        let context = try GraphBenchmark.makeEditorContext()
        let graph = Graph(context: context)
        let math = try XCTUnwrap(addOperandNode(to: graph, context: context, kind: .math, elementType: elementType,
                                                sources: bIsStream ? ["b": .stream] : [:]) as? StreamMathNode)
        math.mathOperation = operation

        let publishedA = try Element.publishStream(valuesA, allocator: context.gpuAllocator).attribute
        let streamA = try GPUStream<Element>(attribute: publishedA)
        let inputA = try XCTUnwrap(math.findPort(named: "inputA") as NodePort<GPUStream<Element>>?)
        if bIsStream
        {
            let streamB = try GPUStream<Element>(attribute: try Element.publishStream(valuesB, allocator: context.gpuAllocator).attribute)
            let inputB = try XCTUnwrap(math.findPort(named: "inputB") as NodePort<GPUStream<Element>>?)
            inputB.value = streamB
        }
        else
        {
            try XCTUnwrap(math.findPort(named: "inputBValue") as Fabric.Port?).sendBoxed(bValue)
        }
        try XCTUnwrap(math.findPort(named: "inputCValue") as Fabric.Port?).sendBoxed(cValue)

        let renderer = GraphRenderer(context: context, graph: graph)
        renderer.resize(size: (width: 16, height: 16), scaleFactor: 1)
        try renderer.startExecution()
        defer { try? renderer.stopExecution() }

        var gpuMilliseconds: [Double] = []
        for frame in 0 ..< Self.warmupFrames + Self.measuredFrames
        {
            inputA.value = streamA
            let commandBuffer = try XCTUnwrap(renderer.makeCommandBuffer())
            try renderer.execute(graph: graph, executionInfo: executionInfo(frame: frame), renderPassDescriptor: MTLRenderPassDescriptor(),
                                 commandBuffer: commandBuffer)
            commandBuffer.commit()
            commandBuffer.waitUntilCompleted()
            XCTAssertEqual(commandBuffer.status, .completed)
            if frame >= Self.warmupFrames
            {
                gpuMilliseconds.append((commandBuffer.gpuEndTime - commandBuffer.gpuStartTime) * 1000)
            }
        }

        let median = gpuMilliseconds.sorted()[gpuMilliseconds.count / 2]
        let inputBytes = publishedA.layout.byteStride * (bIsStream ? 2 : 1)
        let outputBytes = StreamKernel.outputStorage(elementType).byteStride
        let megabytes = Double(valuesA.count * (inputBytes + outputBytes)) / 1_000_000
        let gigabytesPerSecond = megabytes / median
        print("[StreamKernelBenchmark] GPU \(label): \(valuesA.count) elements, \(Self.milliseconds(megabytes, digits: 0)) MB, "
              + "median \(Self.milliseconds(median, digits: 3)) ms, \(Self.milliseconds(gigabytesPerSecond, digits: 0)) GB/s")
    }

    /// `nodeCount` operand nodes, element types taken in turn from `elementTypes`, timed from
    /// `startExecution`, which enables and so compiles every one, through the first frame.
    private func measureCompile(label: String, nodeCount: Int, elementTypes: [PortType], kind: NodeKind = .math) throws
    {
        try XCTSkipUnless(MTLCreateSystemDefaultDevice() != nil, "Metal is unavailable.")
        let context = try GraphBenchmark.makeEditorContext()
        let graph = Graph(context: context)
        let stream = try makeStream([simd_float4(1, 2, 3, 4)], context: context)
        for index in 0 ..< nodeCount
        {
            let node = addOperandNode(to: graph, context: context, kind: kind, elementType: elementTypes[index % elementTypes.count], sources: [:])
            if let inputA = node.findPort(named: "inputA") as NodePort<GPUStream<simd_float4>>? { inputA.value = stream }
        }

        let renderer = GraphRenderer(context: context, graph: graph)
        renderer.resize(size: (width: 16, height: 16), scaleFactor: 1)
        let start = CFAbsoluteTimeGetCurrent()
        try renderer.startExecution()
        let started = CFAbsoluteTimeGetCurrent()
        let commandBuffer = try XCTUnwrap(renderer.makeCommandBuffer())
        try renderer.execute(graph: graph, executionInfo: executionInfo(frame: 0), renderPassDescriptor: MTLRenderPassDescriptor(),
                             commandBuffer: commandBuffer)
        let firstFrame = CFAbsoluteTimeGetCurrent()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        try renderer.stopExecution()

        let startMilliseconds = (started - start) * 1000
        let firstFrameMilliseconds = (firstFrame - started) * 1000
        print("[StreamKernelBenchmark] Compile \(label): start \(Self.milliseconds(startMilliseconds, digits: 1)) ms "
              + "(\(Self.milliseconds(startMilliseconds / Double(nodeCount), digits: 2)) ms per node), "
              + "first frame \(Self.milliseconds(firstFrameMilliseconds, digits: 1)) ms")
    }
}
