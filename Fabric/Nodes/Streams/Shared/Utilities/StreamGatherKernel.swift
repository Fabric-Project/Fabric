//
//  StreamGatherKernel.swift
//  Fabric
//

import Foundation
import Metal
import Satin

/// Copies stream elements to new places on the GPU, as bytes, so one kernel serves every stream
/// type, Bool and Transform included: each output element is the input element an index names
/// (Stream Gather), or the one `offset` places along, wrapping or clamping at the ends (Stream
/// Offset). An index that names no valid element, -1 included, gives zeros.
enum StreamGatherKernel
{
    enum Mode: UInt32
    {
        case indices = 0
        case wrap = 1
        case clamp = 2
    }

    static let functionNames = ["streamGather"]

    private struct Uniforms
    {
        var capacity: UInt32
        var elementSize: UInt32
        var inputStride: UInt32
        var inputOffset: UInt32
        var inputCapacity: UInt32
        var inputHasGPUCount: UInt32
        var outputStride: UInt32
        var mode: UInt32
        var offset: Int32
        var indexStride: UInt32
        var indexOffset: UInt32
        var reserved: UInt32 = 0
    }

    /// Writes `count` elements of `input` into a new buffer, each the element `indices` names, or,
    /// without them, the one `offset` along by `mode`; and sends it on `output` with `count`. An empty
    /// result goes out through `emptyStreams`, so it allocates nothing and holds no input buffer.
    static func encode(pipeline: MTLComputePipelineState, input: AnyGPUStream, indices: GPUStream<Int>?, mode: Mode, offset: Int,
                       count: GPUStreamCount, output: any GPUStreamPort, label: String,
                       emptyStreams: EmptyStreamCache, placeholder: MTLBuffer,
                       commandBuffer: MTLCommandBuffer, allocator: GPUAllocator) throws
    {
        guard count.capacity > 0 else
        {
            try emptyStreams.send(layout: packedLayout(of: input.attribute.layout), to: output, count: count, placeholder: placeholder)
            return
        }
        let gathered = try gather(pipeline: pipeline, input: input.attribute, inputCount: input.count, indices: indices, mode: mode, offset: offset,
                                  capacity: count.capacity, label: label, commandBuffer: commandBuffer, allocator: allocator)
        try output.sendStream(attribute: gathered, count: count)
    }

    /// `layout`'s elements packed as Points and streams publish them: three components take four's room.
    static func packedLayout(of layout: AttributeLayout) -> AttributeLayout
    {
        let stride = layout.components == 3 ? layout.scalar.byteSize * 4 : layout.elementSize
        return AttributeLayout(scalar: layout.scalar, components: layout.components, byteOffset: 0, byteStride: stride)
    }

    /// `capacity` elements of `input` (valid up to `inputCount`) in a new published attribute of the
    /// same element layout, packed, each the element `indices` names, or the one `offset` along.
    static func gather(pipeline: MTLComputePipelineState, input: PublishedAttribute, inputCount: GPUStreamCount, indices: GPUStream<Int>?,
                       mode: Mode, offset: Int, capacity: Int, label: String,
                       commandBuffer: MTLCommandBuffer, allocator: GPUAllocator) throws -> PublishedAttribute
    {
        let layout = input.layout
        let outputLayout = packedLayout(of: layout)
        let outputStride = outputLayout.byteStride
        // Nothing reads an empty attribute, so it wraps the input's buffer rather than a new one.
        guard capacity > 0 else { return PublishedAttribute(adopting: input.buffer, layout: outputLayout, count: 0) }
        let buffer = try allocator.makeBuffer(length: capacity * outputStride, memoryClass: .gpuOnly, label: label)

        var uniforms = Uniforms(capacity: UInt32(capacity), elementSize: UInt32(layout.elementSize),
                                inputStride: UInt32(layout.byteStride), inputOffset: UInt32(layout.byteOffset),
                                inputCapacity: UInt32(inputCount.capacity), inputHasGPUCount: 0, outputStride: UInt32(outputStride),
                                mode: mode.rawValue, offset: Int32(clamping: offset),
                                indexStride: UInt32(indices?.attribute.layout.byteStride ?? 4),
                                indexOffset: UInt32(indices?.attribute.layout.byteOffset ?? 0))
        var liveCount: DrawArguments?
        if case let .gpu(arguments, _) = inputCount
        {
            liveCount = arguments
            uniforms.inputHasGPUCount = 1
        }
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else
        {
            throw FabricError(.execution(.gpu), severity: .recoverable, message: "Unable to encode \(label)")
        }
        encoder.label = label
        encoder.setComputePipelineState(pipeline)
        encoder.setBuffer(input.buffer, offset: 0, index: 0)
        encoder.setBuffer(buffer, offset: 0, index: 1)
        encoder.setBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 2)
        // Unused inputs are bound to the input, which the kernel never reads as them.
        encoder.setBuffer(liveCount?.buffer ?? input.buffer, offset: liveCount?.offset ?? 0, index: 3)
        encoder.setBuffer(indices?.attribute.buffer ?? input.buffer, offset: 0, index: 4)
        BaseGPUPointsNode.dispatchPerPoint(encoder, pipeline: pipeline, count: capacity)
        encoder.endEncoding()
        return PublishedAttribute(adopting: buffer, layout: outputLayout, count: capacity)
    }

    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct StreamGatherUniforms {
        uint capacity;
        uint elementSize;
        uint inputStride;
        uint inputOffset;
        uint inputCapacity;
        uint inputHasGPUCount;
        uint outputStride;
        uint mode;        // 0 by index, 1 offset wrapping, 2 offset clamping
        int offset;
        uint indexStride;
        uint indexOffset;
        uint reserved;
    };

    kernel void streamGather(device const uchar *input [[buffer(0)]],
                             device uchar *output [[buffer(1)]],
                             constant StreamGatherUniforms &u [[buffer(2)]],
                             device const uint *inputCount [[buffer(3)]],
                             device const uchar *indices [[buffer(4)]],
                             uint id [[thread_position_in_grid]]) {
        if (id >= u.capacity) { return; }
        const int live = int(u.inputHasGPUCount != 0 ? min(inputCount[0], u.inputCapacity) : u.inputCapacity);
        int source = -1;
        if (u.mode == 0) {
            source = *(device const int *)(indices + u.indexOffset + id * u.indexStride);
        } else if (live > 0) {
            const int along = int(id) + u.offset;
            source = u.mode == 1 ? ((along % live) + live) % live : clamp(along, 0, live - 1);
        }
        device uchar *destination = output + id * u.outputStride;
        if (source < 0 || source >= live) {
            for (uint byte = 0; byte < u.elementSize; byte++) { destination[byte] = 0; }
            return;
        }
        device const uchar *element = input + u.inputOffset + uint(source) * u.inputStride;
        for (uint byte = 0; byte < u.elementSize; byte++) { destination[byte] = element[byte]; }
    }
    """
}
