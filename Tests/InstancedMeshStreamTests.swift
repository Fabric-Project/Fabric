import Testing
import Foundation
import Metal
import simd
@testable import Fabric
import Satin

@Suite("Instanced Mesh from a Transform stream", .serialized)
struct InstancedMeshStreamTests
{
    /// Lit pixels after drawing a small plane once per transform in `offsets`, drawn up to `gpuCount` when given.
    private func litPixels(offsets: [Float], gpuCount: UInt32? = nil) throws -> Int
    {
        try draw(offsets: offsets, gpuCount: gpuCount).litPixels
    }

    /// Draws as `litPixels` does, and gives the mesh drawn too.
    private func draw(offsets: [Float], gpuCount: UInt32? = nil) throws -> (litPixels: Int, mesh: InstancedMesh?)
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 64, renderHeight: 64) else { return (0, nil) }
        let graph = Graph(context: harness.context)
        let plane = PlaneGeometryNode(context: harness.context)
        plane.inputWidth.value = 0.3
        let material = BasicColorMaterialNode(context: harness.context)
        let mesh = InstancedMeshNode(context: harness.context)
        for node in [plane, material, mesh] as [Node] { graph.addNode(node) }
        graph.connect(plane.outputGeometry, to: mesh.inputGeometry)
        graph.connect(material.outputMaterial, to: mesh.inputMaterial)

        let transforms = ContiguousArray(offsets.map { offset -> simd_float4x4 in
            var transform = matrix_identity_float4x4
            transform.columns.3 = simd_float4(offset, 0, 0, 1)
            return transform
        })
        let attribute = try simd_float4x4.publishStream(transforms, allocator: harness.context.gpuAllocator).attribute
        var count = GPUStreamCount.known(transforms.count)
        if let gpuCount
        {
            let arguments = try #require(harness.context.device.makeBuffer(length: PointsDrawArguments.recordLength, options: .storageModeShared))
            arguments.contents().storeBytes(of: gpuCount, as: UInt32.self)
            count = .gpu(try PointsDrawArguments(buffer: arguments, offset: 0), capacity: transforms.count)
        }
        mesh.inputTransforms.value = try GPUStream(attribute: attribute, count: count)

        let renderer = harness.graphRenderer(for: graph)
        try renderer.startExecution()
        defer { try? renderer.stopExecution() }
        let texture = try harness.execute(graph: graph, executionInfo: harness.makeExecutionInfo(), drawScene: true)
        #expect(mesh.deriveStatuses().isEmpty)
        return (try lit(texture, harness), mesh.object)
    }

    @Test("Transforms the CPU wrote give the mesh bounds around every copy, so it culls; a GPU count leaves them unknown")
    func cpuWrittenTransformsCull() throws
    {
        let known = try draw(offsets: [-0.5, 0.5])
        let mesh = try #require(known.mesh)
        #expect(mesh.cullingBounds != nil)
        // A plane 0.3 wide at x -0.5 and 0.5.
        #expect(abs(try #require(mesh.worldBounds).min.x - -0.65) < 1e-4)
        #expect(abs(try #require(mesh.worldBounds).max.x - 0.65) < 1e-4)

        let counted = try draw(offsets: [-0.5, 0.5], gpuCount: 1)
        #expect(try #require(counted.mesh).cullingBounds == nil)
    }

    @Test("Each transform draws a copy, and a GPU count draws only that many")
    func transformsDrawCopies() throws
    {
        let one = try litPixels(offsets: [0])
        let two = try litPixels(offsets: [-0.5, 0.5])
        let empty = try litPixels(offsets: [-0.5, 0.5], gpuCount: 0)
        #expect(empty == 0)
        let counted = try litPixels(offsets: [-0.5, 0.5], gpuCount: 1)
        #expect(one > 0)
        #expect(two > one * 3 / 2, "two separate copies light about twice the pixels")
        #expect(counted > 0 && counted < two, "a GPU count of one draws one copy")
    }

    private func lit(_ texture: MTLTexture, _ harness: GraphExecutionTestHarness) throws -> Int
    {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: texture.pixelFormat, width: texture.width,
                                                                  height: texture.height, mipmapped: false)
        descriptor.storageMode = .shared
        guard let readback = harness.context.device.makeTexture(descriptor: descriptor),
              let commandBuffer = harness.renderer.commandQueue.makeCommandBuffer(),
              let blit = commandBuffer.makeBlitCommandEncoder()
        else { throw GraphExecutionTestFailure("Failed to make the readback texture") }
        blit.copy(from: texture, to: readback)
        blit.endEncoding()
        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()
        var bytes = [UInt8](repeating: 0, count: texture.width * texture.height * 4)
        bytes.withUnsafeMutableBytes { buffer in
            if let baseAddress = buffer.baseAddress
            {
                readback.getBytes(baseAddress, bytesPerRow: texture.width * 4,
                                  from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
            }
        }
        let background = Array(bytes[0 ..< 4])
        return stride(from: 0, to: bytes.count, by: 4).filter { Array(bytes[$0 ..< $0 + 4]) != background }.count
    }
}
