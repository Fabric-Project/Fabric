//
//  StreamSplitKernel.swift
//  Fabric
//

import Foundation
import Metal
import Satin

/// Splits one stream into several on the GPU, block-cyclically: Block Size elements to the first
/// stream, the next Block Size to the second, and so on, round and round. A block size of 1 deals
/// elements in turn, as Stream Deinterleave does; a block size of 0 cuts the stream into one block
/// per output, as Stream Split's Planar mode does. Every output keeps only whole rounds, so all
/// have the same count. Copies bytes, so it serves every stream type.
enum StreamSplitKernel
{
    /// The block size that cuts the stream into one equal block per output.
    static let planarBlockSize = 0

    static let functionNames = ["streamSplit", "streamSplitCount"]

    private struct Uniforms
    {
        var inputCapacity: UInt32
        var outputCapacity: UInt32
        var elementSize: UInt32
        var inputStride: UInt32
        var inputOffset: UInt32
        var outputStride: UInt32
        var streamCount: UInt32
        var blockSize: UInt32
        var stream: UInt32
        var hasGPUCount: UInt32
        var reserved0: UInt32 = 0
        var reserved1: UInt32 = 0
    }

    /// How many elements each of `streamCount` outputs takes from `count` elements: whole rounds of
    /// `blockSize` elements to each output, or, at the planar block size, a whole share of them.
    static func outputCount(of count: Int, streamCount: Int, blockSize: Int) -> Int
    {
        guard streamCount > 0 else { return 0 }
        guard blockSize != planarBlockSize else { return count / streamCount }
        let round = blockSize * streamCount
        return (count / round) * blockSize
    }

    /// A block size the kernel can use: at least 1, and no larger than the stream, past which no
    /// output takes any element anyway. The planar block size stays as it is.
    static func clampedBlockSize(_ blockSize: Int, capacity: Int) -> Int
    {
        guard blockSize != planarBlockSize else { return planarBlockSize }
        return max(1, min(blockSize, max(capacity, 1)))
    }

    /// Splits `input` into one new stream per port of `outputs`, sent with their shared count.
    /// Returns how many elements were left out because they make no whole round, when the CPU knows
    /// the count; nil when the GPU wrote it.
    @discardableResult
    static func encode(pipelines: [MTLComputePipelineState], input: AnyGPUStream, outputs: [any GPUStreamPort], blockSize: Int, label: String,
                       commandBuffer: MTLCommandBuffer, allocator: GPUAllocator) throws -> Int?
    {
        let streamCount = outputs.count
        let inputCapacity = input.count.capacity
        let block = clampedBlockSize(blockSize, capacity: inputCapacity)
        let outputCapacity = outputCount(of: inputCapacity, streamCount: streamCount, blockSize: block)

        let layout = input.attribute.layout
        // Packed as streams publish them: three components take four's room.
        let outputStride = layout.components == 3 ? layout.scalar.byteSize * 4 : layout.elementSize
        let outputLayout = AttributeLayout(scalar: layout.scalar, components: layout.components, byteOffset: 0, byteStride: outputStride)
        // Nothing reads an empty output, so each wraps the input's buffer rather than a new one.
        let buffers = try outputs.indices.map { stream in
            outputCapacity > 0
                ? try allocator.makeBuffer(length: outputCapacity * outputStride, memoryClass: .gpuOnly, label: "\(label) \(stream + 1)")
                : input.attribute.buffer
        }

        var count = GPUStreamCount.known(outputCapacity)
        if outputCapacity > 0
        {
            var liveCount: PointsDrawArguments?
            var splitCount: PointsDrawArguments?
            if case let .gpu(arguments, _) = input.count
            {
                liveCount = arguments
                let record = try allocator.makeBuffer(length: PointsDrawArguments.recordLength, memoryClass: .gpuOnly, label: "\(label) Count")
                splitCount = try PointsDrawArguments(buffer: record, offset: 0)
            }
            var uniforms = Uniforms(inputCapacity: UInt32(inputCapacity), outputCapacity: UInt32(outputCapacity),
                                    elementSize: UInt32(layout.elementSize), inputStride: UInt32(layout.byteStride),
                                    inputOffset: UInt32(layout.byteOffset), outputStride: UInt32(outputStride),
                                    streamCount: UInt32(streamCount), blockSize: UInt32(block), stream: 0,
                                    hasGPUCount: liveCount == nil ? 0 : 1)
            guard let encoder = commandBuffer.makeComputeCommandEncoder() else
            {
                throw FabricError(.execution(.gpu), severity: .recoverable, message: "Unable to encode \(label)")
            }
            encoder.label = label
            encoder.setComputePipelineState(pipelines[0])
            encoder.setBuffer(input.attribute.buffer, offset: 0, index: 0)
            // Without a GPU count, the input stands in; the kernels never read it as one.
            encoder.setBuffer(liveCount?.buffer ?? input.attribute.buffer, offset: liveCount?.offset ?? 0, index: 3)
            for (stream, buffer) in buffers.enumerated()
            {
                uniforms.stream = UInt32(stream)
                encoder.setBuffer(buffer, offset: 0, index: 1)
                encoder.setBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 2)
                BaseGPUPointsNode.dispatchPerPoint(encoder, pipeline: pipelines[0], count: outputCapacity)
            }
            if let splitCount
            {
                // Every output's count the GPU wrote, as the whole draw record a count is.
                encoder.setComputePipelineState(pipelines[1])
                encoder.setBuffer(splitCount.buffer, offset: splitCount.offset, index: 4)
                encoder.dispatchThreads(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
                count = .gpu(splitCount, capacity: outputCapacity)
            }
            encoder.endEncoding()
        }

        for (output, buffer) in zip(outputs, buffers)
        {
            try output.sendStream(attribute: PublishedAttribute(adopting: buffer, layout: outputLayout, count: outputCapacity), count: count)
        }

        guard case .known = input.count else { return nil }
        return inputCapacity - outputCapacity * streamCount
    }

    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct StreamSplitUniforms {
        uint inputCapacity;
        uint outputCapacity;
        uint elementSize;
        uint inputStride;
        uint inputOffset;
        uint outputStride;
        uint streamCount;
        uint blockSize;    // 0 cuts the stream into one block per output
        uint stream;       // the output this dispatch writes
        uint hasGPUCount;
        uint reserved0;
        uint reserved1;
    };

    // Each output's count and the block size, from the count the GPU wrote or the capacity: whole
    // rounds of a block per output, or one whole share per output when the block size is 0.
    static uint2 streamSplitShape(constant StreamSplitUniforms &u, device const uint *gpuCount) {
        const uint live = u.hasGPUCount != 0 ? min(gpuCount[0], u.inputCapacity) : u.inputCapacity;
        if (u.blockSize == 0) {
            const uint share = live / u.streamCount;
            return uint2(share, max(share, 1u));
        }
        const ulong round = ulong(u.blockSize) * ulong(u.streamCount);
        return uint2(uint(ulong(live) / round) * u.blockSize, u.blockSize);
    }

    // Element id of output `stream` is the input's element in round id / block, at the output's
    // block in that round, id % block along it; past the output's count, zeros.
    kernel void streamSplit(device const uchar *input [[buffer(0)]],
                            device uchar *output [[buffer(1)]],
                            constant StreamSplitUniforms &u [[buffer(2)]],
                            device const uint *gpuCount [[buffer(3)]],
                            uint id [[thread_position_in_grid]]) {
        if (id >= u.outputCapacity) { return; }
        const uint2 shape = streamSplitShape(u, gpuCount);
        device uchar *destination = output + id * u.outputStride;
        if (id >= shape.x) {
            for (uint byte = 0; byte < u.elementSize; byte++) { destination[byte] = 0; }
            return;
        }
        const uint block = shape.y;
        const ulong source = ulong(id / block) * ulong(block) * ulong(u.streamCount) + ulong(u.stream) * ulong(block) + ulong(id % block);
        device const uchar *element = input + u.inputOffset + source * u.inputStride;
        for (uint byte = 0; byte < u.elementSize; byte++) { destination[byte] = element[byte]; }
    }

    // MTLDrawPrimitivesIndirectArguments: each output's count, one instance, starting at 0.
    kernel void streamSplitCount(constant StreamSplitUniforms &u [[buffer(2)]],
                                 device const uint *gpuCount [[buffer(3)]],
                                 device uint *counted [[buffer(4)]],
                                 uint id [[thread_position_in_grid]]) {
        if (id != 0) { return; }
        counted[0] = streamSplitShape(u, gpuCount).x;
        counted[1] = 1;
        counted[2] = 0;
        counted[3] = 0;
    }
    """
}
