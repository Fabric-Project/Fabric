import Testing
import Foundation
import Metal
import simd
@testable import Fabric
import Satin

@Suite("Stream Broadcast and Index Stream")
struct BroadcastAndIndexStreamTests
{
    private func port<Value>(_ node: Node, _ name: String, as _: Value.Type) throws -> NodePort<Value>
    {
        try #require(node.findPort(named: name) as NodePort<Value>?)
    }

    private func read<Element: GPUStreamElement>(_ stream: GPUStream<Element>) -> ContiguousArray<Element>
    {
        Element.readStream(stream.attribute.buffer.contents(), layout: stream.attribute.layout, count: stream.count.capacity)
    }

    @Test("Stream Broadcast repeats its value Count times, for every stream type")
    func broadcastRepeatsTheValue() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let vectors = StreamBroadcastNode(context: harness.context, strategy: PortType.Vector3)
        #expect(vectors.ports.map(\.name) == ["Value", "Count", "Stream"])
        try port(vectors, "inputValue", as: simd_float3.self).value = [1, 2, 3]
        vectors.inputCount.value = 4
        try harness.execute(vectors)
        let stream = try #require(try port(vectors, "outputStream", as: GPUStream<simd_float3>.self).value)
        #expect(stream.count == .known(4))
        #expect(read(stream) == ContiguousArray(repeating: [1, 2, 3], count: 4))

        let flags = StreamBroadcastNode(context: harness.context, strategy: PortType.Bool)
        try port(flags, "inputValue", as: Bool.self).value = true
        flags.inputCount.value = 3
        try harness.execute(flags)
        #expect(read(try #require(try port(flags, "outputStream", as: GPUStream<Bool>.self).value)) == [true, true, true])

        let empty = StreamBroadcastNode(context: harness.context, strategy: PortType.Int)
        try port(empty, "inputValue", as: Int.self).value = 7
        empty.inputCount.value = 0
        try harness.execute(empty)
        #expect(try port(empty, "outputStream", as: GPUStream<Int>.self).value?.count == .known(0), "no elements is a stream, not none")
    }

    @Test("Index Stream numbers every element, with the stream's count")
    func indexStreamNumbersElements() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let node = StreamIndexNode(context: harness.context, strategy: PortType.Vector4)
        #expect(node.ports.map(\.name) == ["Stream", "Index", "Fraction"])
        let colors = try simd_float4.publishStream(ContiguousArray(repeating: .one, count: 5), allocator: harness.context.gpuAllocator).attribute
        try port(node, "inputStream", as: GPUStream<simd_float4>.self).value = try GPUStream(attribute: colors)
        try harness.execute(node)
        let indices = try #require(node.outputIndex.value)
        #expect(indices.count == .known(5))
        #expect(read(indices) == [0, 1, 2, 3, 4])
    }

    @Test("Index Stream carries a count the GPU wrote")
    func indexStreamCarriesAGPUCount() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let node = StreamIndexNode(context: harness.context, strategy: PortType.Float)
        let values = try Float.publishStream(ContiguousArray(repeating: 1, count: 6), allocator: harness.context.gpuAllocator).attribute
        let arguments = try #require(harness.context.device.makeBuffer(length: PointsDrawArguments.recordLength, options: .storageModeShared))
        let count = GPUStreamCount.gpu(try PointsDrawArguments(buffer: arguments, offset: 0), capacity: 6)
        try port(node, "inputStream", as: GPUStream<Float>.self).value = try GPUStream(attribute: values, count: count)
        try harness.execute(node)
        let indices = try #require(node.outputIndex.value)
        #expect(indices.count == count)
        #expect(read(indices) == [0, 1, 2, 3, 4, 5], "every index up to the capacity, drawn up to the GPU's count")
    }
}
