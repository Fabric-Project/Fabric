import Testing
import Metal
import simd
@testable import Fabric
import Satin

@Suite("Stream review regressions", .serialized)
struct StreamReviewRegressionTests {
    private func execute(_ node: Node, harness: GraphExecutionTestHarness) throws -> MTLCommandBuffer {
        try node.enableExecution(renderer: harness.renderer)
        let commands = try #require(harness.renderer.makeCommandBuffer())
        try node.execute(renderer: harness.renderer, executionInfo: harness.makeExecutionInfo(),
                         renderPassDescriptor: MTLRenderPassDescriptor(), commandBuffer: commands)
        return commands
    }

    private func read(_ attribute: PublishedAttribute, commands: MTLCommandBuffer, device: MTLDevice) throws -> [Float] {
        let buffer = try #require(device.makeBuffer(length: attribute.buffer.length, options: .storageModeShared))
        let blit = try #require(commands.makeBlitCommandEncoder())
        blit.copy(from: attribute.buffer, sourceOffset: 0, to: buffer, destinationOffset: 0, size: buffer.length)
        blit.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        #expect(commands.status == .completed)
        return (0..<attribute.count).flatMap { element in
            (0..<attribute.layout.components).map { component in
                buffer.contents().load(fromByteOffset: attribute.layout.byteOffset + element * attribute.layout.byteStride + component * 4, as: Float.self)
            }
        }
    }

    @Test("Transform Points handles singular normals and transforms previous positions")
    func transformedAttributes() throws {
        let harness = try #require(GraphExecutionTestHarness())
        let position = try SIMD3<Float>.publishStream([SIMD3(1, 2, 3)], allocator: harness.context.gpuAllocator).attribute
        let normal = try SIMD3<Float>.publishStream([SIMD3(0, 1, 0)], allocator: harness.context.gpuAllocator).attribute
        let node = TransformPointsNode(context: harness.context)
        node.inputPoints.value = try Satin.Points(attributes: [(.position, position), (.previousPosition, position), (.normal, normal)], bounds: nil)
        var transform = matrix_identity_float4x4
        transform.columns.1.y = 0
        transform.columns.3.x = 5
        node.inputTransform.value = transform
        let commands = try execute(node, harness: harness)
        let points = try #require(node.outputPoints.value)
        let previous = try #require(points.attributes.first { $0.0 == .previousPosition }?.1)
        #expect(previous !== position)
        let normals = try #require(points.attributes.first { $0.0 == .normal }?.1)
        #expect(try read(normals, commands: commands, device: harness.context.device) == [0, 0, 0])
        let readCommands = try #require(harness.renderer.makeCommandBuffer())
        #expect(try read(previous, commands: readCommands, device: harness.context.device) == [6, 0, 3])
    }

    @Test("Interleave compiles every stream type")
    func allInterleaveTypes() throws {
        let harness = try #require(GraphExecutionTestHarness())
        for type in PortType.streamElementTypes {
            let node = StreamInterleaveNode(context: harness.context, strategy: type)
            try node.enableExecution(renderer: harness.renderer)
            #expect(node.deriveStatuses().isEmpty, "Interleave failed for \(type)")
            try node.disableExecution(renderer: harness.renderer)
        }
    }

    @Test("Image sampling clamps extreme steps", arguments: [Int.max, Int.min, 0, 3])
    func imageStep(step: Int) throws {
        let harness = try #require(GraphExecutionTestHarness())
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 4, height: 4, mipmapped: false)
        let texture = try #require(harness.context.device.makeTexture(descriptor: descriptor))
        let node = ImageToStreamNode(context: harness.context)
        node.inputImage.value = .unmanaged(texture: texture)
        node.inputStep.value = step
        let commands = try execute(node, harness: harness)
        commands.commit()
        commands.waitUntilCompleted()
        #expect(commands.status == .completed)
        #expect(node.outputCount.value == (step == Int.max ? 1 : step == 3 ? 4 : 16))
    }
}
