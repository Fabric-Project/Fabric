//
//  StreamIndexFractions.swift
//  Fabric
//

import Foundation
import Metal
import Satin

/// Each element's index and fraction, for Points Index and Stream Index: Index counts 0, 1, 2… as
/// an Int stream, and Fraction runs from 0 at the first element to 1 at the last as a Float stream.
/// A count a GPU pass wrote is read on the GPU, so Fraction spans only the elements it counted.
/// The indices are kept while the capacity stays, and the fractions while a CPU-known count stays.
final class StreamIndexFractions
{
    private let kernel = ComputeKernel()

    /// The indices 0 ..< capacity, kept while the capacity stays.
    private var sequence: PublishedAttribute?
    private var knownCount: Int?
    private var knownFraction: PublishedAttribute?

    /// What the last compile reported, or nil when it compiled.
    var failure: String? { kernel.failure }

    func compile(device: MTLDevice)
    {
        kernel.compile(source: Self.kernelSource, functionNames: ["streamFractionsKernel"], device: device)
    }

    /// Drops the compiled kernel and the kept streams, for a node that is disabled.
    func release()
    {
        kernel.release()
        sequence = nil
        knownCount = nil
        knownFraction = nil
    }

    /// The index of each of `count`'s elements, made on the CPU; they depend only on its capacity.
    func index(count: GPUStreamCount, allocator: GPUAllocator) throws -> GPUStream<Int>
    {
        let capacity = count.capacity
        let sequence: PublishedAttribute
        if let kept = self.sequence, kept.count == capacity
        {
            sequence = kept
        }
        else
        {
            sequence = try Int.publishStream(ContiguousArray(0 ..< capacity), allocator: allocator).attribute
            self.sequence = sequence
        }
        return try GPUStream(attribute: sequence, count: count)
    }

    /// The fraction of each of `count`'s elements; nil when the kernel isn't compiled.
    func fraction(count: GPUStreamCount, allocator: GPUAllocator, label: String, commandBuffer: MTLCommandBuffer) throws -> GPUStream<Float>?
    {
        if case .known(let known) = count, known == knownCount, let knownFraction
        {
            return try GPUStream(attribute: knownFraction, count: count)
        }

        guard let pipeline = kernel.pipelines?.first else { return nil }

        let capacity = count.capacity
        let fractions = try allocator.makeBuffer(length: max(capacity, 1) * MemoryLayout<Float>.stride, memoryClass: .gpuOnly,
                                                 label: label + " Fraction")

        guard let encoder = commandBuffer.makeComputeCommandEncoder() else
        {
            throw FabricError(.execution(.gpu), severity: .recoverable, message: "Unable to encode \(label)")
        }
        encoder.label = label
        var uniforms = Uniforms(capacity: UInt32(capacity), hasGPUCount: 0)
        switch count
        {
        case .gpu(let arguments, _):
            uniforms.hasGPUCount = 1
            encoder.setBuffer(arguments.buffer, offset: arguments.offset, index: 1)
        case .known:
            // Never read without a GPU count.
            encoder.setBuffer(fractions, offset: 0, index: 1)
        }
        encoder.setBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
        encoder.setBuffer(fractions, offset: 0, index: 2)
        if capacity > 0
        {
            BaseGPUPointsNode.dispatchPerPoint(encoder, pipeline: pipeline, count: capacity)
        }
        encoder.endEncoding()

        let layout = AttributeLayout(scalar: .float32, components: 1, byteOffset: 0, byteStride: MemoryLayout<Float>.stride)
        let fraction = PublishedAttribute(adopting: fractions, layout: layout, count: capacity)
        if case .known(let known) = count
        {
            knownCount = known
            knownFraction = fraction
        }
        else
        {
            knownCount = nil
            knownFraction = nil
        }
        return try GPUStream(attribute: fraction, count: count)
    }

    private struct Uniforms
    {
        var capacity: UInt32
        var hasGPUCount: UInt32
    }

    static let kernelSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct StreamFractionsUniforms {
        uint capacity;
        uint hasGPUCount;
    };

    kernel void streamFractionsKernel(constant StreamFractionsUniforms &uniforms [[buffer(0)]],
                                      device const uint *gpuCount [[buffer(1)]],
                                      device float *fractions [[buffer(2)]],
                                      uint id [[thread_position_in_grid]]) {
        if (id >= uniforms.capacity) { return; }
        // Fraction spans the elements counted: all of them, or as many as a GPU pass counted.
        const uint live = uniforms.hasGPUCount != 0 ? min(gpuCount[0], uniforms.capacity) : uniforms.capacity;
        fractions[id] = live > 1 ? min(float(id) / float(live - 1), 1.0) : 0.0;
    }
    """
}
