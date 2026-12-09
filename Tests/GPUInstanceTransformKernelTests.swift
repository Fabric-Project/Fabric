import Testing
import Metal
import simd
@testable import Satin

@Suite("GPU instance matrices and draw counts")
struct GPUInstanceTransformKernelTests {
    private func buffer<Value>(_ value: Value, device: MTLDevice) throws -> MTLBuffer {
        var value = value
        return try #require(device.makeBuffer(bytes: &value, length: MemoryLayout<Value>.stride, options: .storageModeShared))
    }

    @Test("Model coordinates and previous instance transforms survive GPU conversion")
    func matrices() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let library = try device.makeLibrary(source: GPUInstanceTransforms.source, options: nil)
        let pipeline = try device.makeComputePipelineState(function: #require(library.makeFunction(name: GPUInstanceTransforms.functionNames[0])))
        let current = simd_float4x4(simd_quatf(angle: .pi / 2, axis: [0, 0, 1]))
        let previous = matrix_identity_float4x4
        var coordinates = matrix_identity_float4x4
        coordinates.columns.3 = [5, 0, 0, 1]
        let currentBuffer = try buffer(current, device: device)
        let previousBuffer = try buffer(previous, device: device)
        let countBuffer = try buffer(UInt32(1), device: device)
        let result = try #require(device.makeBuffer(length: MemoryLayout<InstanceMatrixUniforms>.stride, options: .storageModeShared))
        for previousCount: UInt32 in [1, 0] {
            var uniforms = GPUInstanceTransforms.Uniforms(
                worldMatrix: matrix_identity_float4x4, previousWorldMatrix: matrix_identity_float4x4,
                coordinateTransform: coordinates, previousCoordinateTransform: coordinates,
                capacity: 1, stride: 64, offset: 0, hasGPUCount: 0,
                previousCapacity: previousCount, previousStride: 64, previousOffset: 0, previousHasGPUCount: 0)
            let commands = try #require(device.makeCommandQueue()?.makeCommandBuffer())
            let encoder = try #require(commands.makeComputeCommandEncoder())
            encoder.setComputePipelineState(pipeline)
            encoder.setBuffer(currentBuffer, offset: 0, index: 0)
            encoder.setBuffer(result, offset: 0, index: 1)
            encoder.setBytes(&uniforms, length: MemoryLayout<GPUInstanceTransforms.Uniforms>.stride, index: 2)
            encoder.setBuffer(countBuffer, offset: 0, index: 3)
            encoder.setBuffer(previousBuffer, offset: 0, index: 4)
            encoder.setBuffer(countBuffer, offset: 0, index: 5)
            encoder.dispatchThreads(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
            encoder.endEncoding()
            commands.commit()
            commands.waitUntilCompleted()
            #expect(commands.status == .completed)
            let matrices = result.contents().load(as: InstanceMatrixUniforms.self)
            #expect(simd_distance(matrices.modelMatrix.columns.3, SIMD4<Float>(0, 5, 0, 1)) < 0.0001)
            let expectedPrevious = previousCount == 0 ? matrices.modelMatrix : coordinates
            #expect(matrices.previousModelMatrix == expectedPrevious)
        }
    }

    @Test("Inactive instance capacity is left untouched")
    func inactiveCapacity() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let library = try device.makeLibrary(source: GPUInstanceTransforms.source, options: nil)
        let pipeline = try device.makeComputePipelineState(function: #require(library.makeFunction(name: GPUInstanceTransforms.functionNames[0])))
        let transforms = try buffer(matrix_identity_float4x4, device: device)
        let count = try buffer(UInt32(0), device: device)
        let result = try #require(device.makeBuffer(length: MemoryLayout<InstanceMatrixUniforms>.stride, options: .storageModeShared))
        let bytes = result.contents().bindMemory(to: UInt8.self, capacity: result.length)
        bytes.initialize(repeating: 0x5A, count: result.length)
        var uniforms = GPUInstanceTransforms.Uniforms(
            worldMatrix: matrix_identity_float4x4, previousWorldMatrix: matrix_identity_float4x4,
            coordinateTransform: matrix_identity_float4x4, previousCoordinateTransform: matrix_identity_float4x4,
            capacity: 1, stride: 64, offset: 0, hasGPUCount: 1,
            previousCapacity: 1, previousStride: 64, previousOffset: 0, previousHasGPUCount: 0)
        let commands = try #require(device.makeCommandQueue()?.makeCommandBuffer())
        let encoder = try #require(commands.makeComputeCommandEncoder())
        encoder.setComputePipelineState(pipeline)
        encoder.setBuffer(transforms, offset: 0, index: 0)
        encoder.setBuffer(result, offset: 0, index: 1)
        encoder.setBytes(&uniforms, length: MemoryLayout<GPUInstanceTransforms.Uniforms>.stride, index: 2)
        encoder.setBuffer(count, offset: 0, index: 3)
        encoder.setBuffer(transforms, offset: 0, index: 4)
        encoder.setBuffer(count, offset: 0, index: 5)
        encoder.dispatchThreads(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        #expect(commands.status == .completed)
        #expect((0..<result.length).allSatisfy { bytes[$0] == 0x5A })
    }

    @Test("Indirect counts clamp to capacity, including zero active instances")
    func drawCounts() throws {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let library = try device.makeLibrary(source: GPUInstanceTransforms.source, options: nil)
        let pipeline = try device.makeComputePipelineState(function: #require(library.makeFunction(name: GPUInstanceTransforms.functionNames[1])))
        for count: UInt32 in [0, 1, 20] {
            let instances = try buffer(count, device: device)
            let geometry = try buffer(UInt32(9), device: device)
            let result = try #require(device.makeBuffer(length: 20, options: .storageModeShared))
            var limits = SIMD4<UInt32>(6, 2, 1, 1)
            let commands = try #require(device.makeCommandQueue()?.makeCommandBuffer())
            let encoder = try #require(commands.makeComputeCommandEncoder())
            encoder.setComputePipelineState(pipeline)
            encoder.setBuffer(result, offset: 0, index: 0)
            encoder.setBuffer(instances, offset: 0, index: 1)
            encoder.setBuffer(geometry, offset: 0, index: 2)
            encoder.setBytes(&limits, length: MemoryLayout<SIMD4<UInt32>>.stride, index: 3)
            encoder.dispatchThreads(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
            encoder.endEncoding()
            commands.commit()
            commands.waitUntilCompleted()
            #expect(commands.status == .completed)
            let arguments = result.contents().bindMemory(to: UInt32.self, capacity: 5)
            #expect(arguments[0] == 6)
            #expect(arguments[1] == min(count, 2))
            #expect(arguments[2] == 0 && arguments[3] == 0 && arguments[4] == 0)
        }
    }
}
