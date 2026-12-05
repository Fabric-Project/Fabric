//
//  StreamReduction.swift
//  Fabric
//

import Foundation
import Metal
import Satin

/// Reduces a stream to one value on the GPU, a sum, minimum or maximum: per block of 1024 into
/// partial totals, then the partials the same way, until one is left. Stream Reduce and Stream
/// Bounds run it, then their own kernel that reads the total.
///
/// Elements are reduced in their storage type, so a Vector3 is a `float4` with a zero w. Buffers:
/// the operation, a `uint`, at 0; the partials written at 1; the stream, `inputs.a`, from 2; the
/// partials read at 10, and their count at 11. The bounds kernels find the minimum and maximum in
/// one pass, the maximum's partials written at 13 and read at 14.
enum StreamReduction
{
    enum Operation: UInt32
    {
        case sum = 0
        case minimum = 1
        case maximum = 2
    }

    static let block = 1024
    static let streamFunctionName = "streamReduceStream"
    static let partialsFunctionName = "streamReducePartials"
    static let boundsStreamFunctionName = "streamReduceBoundsStream"
    static let boundsPartialsFunctionName = "streamReduceBoundsPartials"

    /// The reduction kernels for streams of `elementType`, then `kernels`, a node's own, which can
    /// read `inputs.a` through `StreamKernel.inputParameters` from buffer 2, call
    /// `fabricWriteCount`, and name the storage type `FabricReduceValue`.
    static func source(elementType: PortType, kernels: String) -> String
    {
        let storage = StreamKernel.outputStorage(elementType)
        let type = storage.bufferType
        let fields = [StreamKernelField(name: "a", elementType: elementType)]
        let largest = elementType == .Int ? "2147483647" : "INFINITY"
        let smallest = elementType == .Int ? "(-2147483647 - 1)" : "(-INFINITY)"
        let threadParameters = """
            uint group [[threadgroup_position_in_grid]],
            uint t [[thread_index_in_threadgroup]],
            uint lane [[thread_index_in_simdgroup]],
            uint simdGroup [[simdgroup_index_in_threadgroup]],
            uint simdWidth [[threads_per_simdgroup]]
        """
        return """
        #include <metal_stdlib>
        using namespace metal;

        \(StreamKernel.preamble)

        \(StreamKernel.inputsStruct(named: "StreamReductionInputs", fields: fields))

        \(StreamList.writeCountHelper)

        typedef \(type) FabricReduceValue;

        inline FabricReduceValue fabricReduceIdentity(uint operation) {
            return operation == 1 ? FabricReduceValue(\(largest)) : operation == 2 ? FabricReduceValue(\(smallest)) : FabricReduceValue(0);
        }

        inline FabricReduceValue fabricReduceCombine(FabricReduceValue x, FabricReduceValue y, uint operation) {
            return operation == 1 ? min(x, y) : operation == 2 ? max(x, y) : x + y;
        }

        inline FabricReduceValue fabricReduceSimd(FabricReduceValue x, uint operation) {
            return operation == 1 ? simd_min(x) : operation == 2 ? simd_max(x) : simd_sum(x);
        }

        // Combines the threadgroup's totals and writes the group's.
        inline void fabricReduceGroup(FabricReduceValue total, uint operation, device FabricReduceValue *partials,
                                      threadgroup FabricReduceValue *simdTotals,
                                      uint group, uint lane, uint simdGroup, uint simdWidth) {
            total = fabricReduceSimd(total, operation);
            if (lane == 0) { simdTotals[simdGroup] = total; }
            threadgroup_barrier(mem_flags::mem_threadgroup);
            if (simdGroup == 0) {
                const uint groups = (256 + simdWidth - 1) / simdWidth;
                FabricReduceValue groupTotal = lane < groups ? simdTotals[lane] : fabricReduceIdentity(operation);
                groupTotal = fabricReduceSimd(groupTotal, operation);
                if (lane == 0) { partials[group] = groupTotal; }
            }
        }

        kernel void \(streamFunctionName)(constant uint &operation [[buffer(0)]],
            device FabricReduceValue *partials [[buffer(1)]],
        \(StreamKernel.inputParameters(fields, firstBuffer: 2))
        \(threadParameters)) {
        \(StreamKernel.inputsInitializer(structName: "StreamReductionInputs", fields: fields))
            threadgroup FabricReduceValue simdTotals[32];
            const uint length = inputs.a.count();
            const uint base = group * 1024 + t * 4;
            FabricReduceValue total = fabricReduceIdentity(operation);
            for (uint i = 0; i < 4; ++i) {
                if (base + i < length) { total = fabricReduceCombine(total, \(storage.store("inputs.a.read(base + i)")), operation); }
            }
            fabricReduceGroup(total, operation, partials, simdTotals, group, lane, simdGroup, simdWidth);
        }

        kernel void \(partialsFunctionName)(constant uint &operation [[buffer(0)]],
            device FabricReduceValue *partials [[buffer(1)]],
            device const FabricReduceValue *data [[buffer(10)]],
            constant uint &length [[buffer(11)]],
        \(threadParameters)) {
            threadgroup FabricReduceValue simdTotals[32];
            const uint base = group * 1024 + t * 4;
            FabricReduceValue total = fabricReduceIdentity(operation);
            for (uint i = 0; i < 4; ++i) {
                if (base + i < length) { total = fabricReduceCombine(total, data[base + i], operation); }
            }
            fabricReduceGroup(total, operation, partials, simdTotals, group, lane, simdGroup, simdWidth);
        }

        kernel void \(boundsStreamFunctionName)(
            device FabricReduceValue *minimumPartials [[buffer(1)]],
        \(StreamKernel.inputParameters(fields, firstBuffer: 2))
            device FabricReduceValue *maximumPartials [[buffer(13)]],
        \(threadParameters)) {
        \(StreamKernel.inputsInitializer(structName: "StreamReductionInputs", fields: fields))
            threadgroup FabricReduceValue minimumTotals[32];
            threadgroup FabricReduceValue maximumTotals[32];
            const uint length = inputs.a.count();
            const uint base = group * 1024 + t * 4;
            FabricReduceValue low = fabricReduceIdentity(1);
            FabricReduceValue high = fabricReduceIdentity(2);
            for (uint i = 0; i < 4; ++i) {
                if (base + i < length) {
                    const FabricReduceValue element = \(storage.store("inputs.a.read(base + i)"));
                    low = min(low, element);
                    high = max(high, element);
                }
            }
            fabricReduceGroup(low, 1, minimumPartials, minimumTotals, group, lane, simdGroup, simdWidth);
            fabricReduceGroup(high, 2, maximumPartials, maximumTotals, group, lane, simdGroup, simdWidth);
        }

        kernel void \(boundsPartialsFunctionName)(
            device FabricReduceValue *minimumPartials [[buffer(1)]],
            device const FabricReduceValue *minimumData [[buffer(10)]],
            constant uint &length [[buffer(11)]],
            device FabricReduceValue *maximumPartials [[buffer(13)]],
            device const FabricReduceValue *maximumData [[buffer(14)]],
        \(threadParameters)) {
            threadgroup FabricReduceValue minimumTotals[32];
            threadgroup FabricReduceValue maximumTotals[32];
            const uint base = group * 1024 + t * 4;
            FabricReduceValue low = fabricReduceIdentity(1);
            FabricReduceValue high = fabricReduceIdentity(2);
            for (uint i = 0; i < 4; ++i) {
                if (base + i < length) {
                    low = min(low, minimumData[base + i]);
                    high = max(high, maximumData[base + i]);
                }
            }
            fabricReduceGroup(low, 1, minimumPartials, minimumTotals, group, lane, simdGroup, simdWidth);
            fabricReduceGroup(high, 2, maximumPartials, maximumTotals, group, lane, simdGroup, simdWidth);
        }

        \(kernels)
        """
    }

    /// The partial totals for each level of a reduction of `capacity` elements, the last holding
    /// one, the total. Allocated before the encoder opens so a failed allocation can't leave it open.
    static func makeLevels(capacity: Int, elementType: PortType, allocator: GPUAllocator, label: String) throws -> [MTLBuffer]
    {
        let stride = StreamKernel.outputStorage(elementType).byteStride
        var levels: [MTLBuffer] = []
        var remaining = capacity
        repeat
        {
            let groups = max((remaining + block - 1) / block, 1)
            levels.append(try allocator.makeBuffer(length: groups * stride, memoryClass: .gpuOnly, label: label))
            remaining = groups
        } while remaining > 1
        return levels
    }

    /// Reduces the stream bound from buffer 2 into `levels`, from `makeLevels` for the same
    /// capacity; the total is element 0 of the last. Binds buffers 0, 1, 10 and 11.
    static func encode(_ operation: Operation, capacity: Int, levels: [MTLBuffer], encoder: MTLComputeCommandEncoder,
                       stream: MTLComputePipelineState, partials: MTLComputePipelineState)
    {
        var operationIndex = operation.rawValue
        let threadgroup = MTLSize(width: 256, height: 1, depth: 1)
        encoder.setBytes(&operationIndex, length: 4, index: 0)

        var length = capacity
        for (level, buffer) in levels.enumerated()
        {
            let groups = max((length + block - 1) / block, 1)
            if level == 0
            {
                encoder.setComputePipelineState(stream)
            }
            else
            {
                var partialCount = UInt32(length)
                encoder.setComputePipelineState(partials)
                encoder.setBuffer(levels[level - 1], offset: 0, index: 10)
                encoder.setBytes(&partialCount, length: 4, index: 11)
            }
            encoder.setBuffer(buffer, offset: 0, index: 1)
            encoder.dispatchThreadgroups(MTLSize(width: groups, height: 1, depth: 1), threadsPerThreadgroup: threadgroup)
            length = groups
        }
    }

    /// Finds the minimum and maximum of the stream bound from buffer 2 in one pass per level, into
    /// `minimumLevels` and `maximumLevels`, each from `makeLevels` for the same capacity. Binds
    /// buffers 1, 10, 11, 13 and 14.
    static func encodeBounds(capacity: Int, minimumLevels: [MTLBuffer], maximumLevels: [MTLBuffer], encoder: MTLComputeCommandEncoder,
                             stream: MTLComputePipelineState, partials: MTLComputePipelineState)
    {
        let threadgroup = MTLSize(width: 256, height: 1, depth: 1)
        var length = capacity
        for level in 0 ..< min(minimumLevels.count, maximumLevels.count)
        {
            let groups = max((length + block - 1) / block, 1)
            if level == 0
            {
                encoder.setComputePipelineState(stream)
            }
            else
            {
                var partialCount = UInt32(length)
                encoder.setComputePipelineState(partials)
                encoder.setBuffer(minimumLevels[level - 1], offset: 0, index: 10)
                encoder.setBytes(&partialCount, length: 4, index: 11)
                encoder.setBuffer(maximumLevels[level - 1], offset: 0, index: 14)
            }
            encoder.setBuffer(minimumLevels[level], offset: 0, index: 1)
            encoder.setBuffer(maximumLevels[level], offset: 0, index: 13)
            encoder.dispatchThreadgroups(MTLSize(width: groups, height: 1, depth: 1), threadsPerThreadgroup: threadgroup)
            length = groups
        }
    }
}
