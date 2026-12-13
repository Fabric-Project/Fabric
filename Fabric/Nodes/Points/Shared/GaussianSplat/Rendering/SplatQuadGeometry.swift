//
//  SplatQuadGeometry.swift
//  Fabric
//

import Foundation
import Metal
import Satin

/// Binds Points' attributes like any geometry, but draws a 4-vertex triangle strip per splat, one
/// instance each. The material's vertex stage reads each splat's attributes from their buffers by
/// instance (through the Points' `order` when present), so the per-vertex layout isn't used.
///
/// Every live record is a splat: strips and index lists don't apply and are ignored.
final class SplatQuadGeometry: Geometry
{
    /// How many splats to draw.
    enum SplatCount
    {
        case none
        /// The CPU knows the count.
        case known(Int)
        /// Instanced indirect arguments (4 vertices × live splats) a GPU pass wrote.
        case gpu(buffer: MTLBuffer, offset: Int)
    }

    /// Replaced whole when the Points change, so a draw reads one consistent value.
    var splatCount: SplatCount = .none

    init(context: Context)
    {
        super.init(context: context, primitiveType: .triangleStrip)
    }

    override func draw(in context: GeometryDrawContext) throws
    {
        try recordBindings(in: context)
        switch splatCount
        {
        case .none:
            return
        case .known(let count):
            guard count > 0 else { return }
            context.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: count)
        case .gpu(let buffer, let offset):
            context.drawPrimitives(type: .triangleStrip, indirectBuffer: buffer, indirectBufferOffset: offset)
        }
    }
}

/// Turns Points' GPU-written count (a points draw: N vertices) into Splat Geometry's draw (4
/// vertices × N instances), on the GPU, so the count is never read back.
final class SplatQuadArgumentsEncoder
{
    private let pipeline: MTLComputePipelineState

    /// One 4-vertex strip per live splat. `source` is the Points' MTLDrawPrimitivesIndirectArguments
    /// (vertex count = live splats); `capacity` caps it at the records that exist.
    private static let kernelSource = """
    #include <metal_stdlib>
    using namespace metal;

    kernel void splatQuadArguments(device const uint *source [[buffer(0)]],
                                   device MTLDrawPrimitivesIndirectArguments *destination [[buffer(1)]],
                                   constant uint &capacity [[buffer(2)]],
                                   uint id [[thread_position_in_grid]])
    {
        if (id != 0) { return; }
        destination->vertexCount = 4;
        destination->instanceCount = min(source[0], capacity);
        destination->vertexStart = 0;
        destination->baseInstance = 0;
    }
    """

    init(device: MTLDevice) throws
    {
        let library = try device.makeLibrary(source: Self.kernelSource, options: nil)
        guard let function = library.makeFunction(name: "splatQuadArguments") else { throw EncodeError.missingFunction }
        pipeline = try device.makeComputePipelineState(function: function)
    }

    enum EncodeError: Error, CustomStringConvertible
    {
        case noEncoder
        case missingFunction

        var description: String
        {
            switch self
            {
            case .noEncoder: return "Could not encode Splat Geometry's draw count"
            case .missingFunction: return "The splat geometry's Metal library has no splatQuadArguments"
            }
        }
    }

    /// Encodes the conversion of `source` into a new buffer and returns it. A new buffer each time:
    /// draws of the previous Points may still read the old one. Throws, rather than returning a
    /// buffer nothing wrote, when the work can't be encoded.
    func encode(commandBuffer: MTLCommandBuffer, source: DrawArguments, capacity: Int,
                allocator: GPUAllocator) throws -> MTLBuffer
    {
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else { throw EncodeError.noEncoder }
        let destination: MTLBuffer
        do
        {
            destination = try allocator.makeBuffer(length: MemoryLayout<MTLDrawPrimitivesIndirectArguments>.stride,
                                                   memoryClass: .gpuOnly, label: "Splat Quad Arguments")
        }
        catch
        {
            encoder.endEncoding()
            throw error
        }
        encoder.label = "Splat Quad Arguments"
        var capacity = UInt32(clamping: capacity)
        encoder.setComputePipelineState(pipeline)
        encoder.setBuffer(source.buffer, offset: source.offset, index: 0)
        encoder.setBuffer(destination, offset: 0, index: 1)
        encoder.setBytes(&capacity, length: MemoryLayout<UInt32>.stride, index: 2)
        encoder.dispatchThreads(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
        encoder.endEncoding()
        return destination
    }
}
