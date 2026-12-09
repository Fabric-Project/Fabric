//
//  StreamScan.swift
//  Fabric
//

import Foundation
import Metal
import Satin

/// An inclusive prefix sum on the GPU, in place, of any type Metal's `simd_prefix_exclusive_sum`
/// takes: per block of 1024, then the blocks' totals, scanned the same way, added back. Stream
/// Compact scans its places with it in uints, Stream Scan a stream's elements, and Points on Geometry its
/// triangles' areas in floats.
enum StreamScan
{
    static let block = 1024

    /// Two kernels over `device <type>` data: `scanName` scans each block and writes its total,
    /// `addOffsetsName` adds each block the totals before it. Both take the data at buffer 0, the
    /// block totals at 1 and the length, a `uint`, at 2.
    static func source(type: String, scanName: String, addOffsetsName: String) -> String
    {
        """
        kernel void \(scanName)(device \(type) *data [[buffer(0)]],
                                device \(type) *sums [[buffer(1)]],
                                constant uint &length [[buffer(2)]],
                                uint group [[threadgroup_position_in_grid]],
                                uint t [[thread_index_in_threadgroup]],
                                uint lane [[thread_index_in_simdgroup]],
                                uint simdGroup [[simdgroup_index_in_threadgroup]],
                                uint simdWidth [[threads_per_simdgroup]]) {
            threadgroup \(type) simdTotals[32];
            const uint base = group * 1024 + t * 4;
            \(type) items[4];
            \(type) sum = \(type)(0);
            for (uint i = 0; i < 4; ++i) {
                items[i] = base + i < length ? data[base + i] : \(type)(0);
                sum += items[i];
            }

            const \(type) prefix = simd_prefix_exclusive_sum(sum);
            if (lane == simdWidth - 1) { simdTotals[simdGroup] = prefix + sum; }
            threadgroup_barrier(mem_flags::mem_threadgroup);
            if (simdGroup == 0) {
                const uint groups = (256 + simdWidth - 1) / simdWidth;
                const \(type) total = lane < groups ? simdTotals[lane] : \(type)(0);
                const \(type) offset = simd_prefix_exclusive_sum(total);
                if (lane < groups) { simdTotals[lane] = offset; }
            }
            threadgroup_barrier(mem_flags::mem_threadgroup);

            \(type) running = simdTotals[simdGroup] + prefix;
            for (uint i = 0; i < 4; ++i) {
                running += items[i];
                if (base + i < length) { data[base + i] = running; }
            }
            if (t == 255) { sums[group] = running; }
        }

        kernel void \(addOffsetsName)(device \(type) *data [[buffer(0)]],
                                      device const \(type) *sums [[buffer(1)]],
                                      constant uint &length [[buffer(2)]],
                                      uint group [[threadgroup_position_in_grid]],
                                      uint t [[thread_index_in_threadgroup]]) {
            if (group == 0) { return; }
            const \(type) offset = sums[group - 1];
            const uint base = group * 1024 + t * 4;
            for (uint i = 0; i < 4; ++i) {
                if (base + i < length) { data[base + i] += offset; }
            }
        }
        """
    }

    /// The block totals for each level of a scan of `count` elements of `stride` bytes, allocated
    /// before the encoder opens so a failed allocation can't leave it open.
    static func makeScratch(count: Int, stride: Int, allocator: GPUAllocator, label: String) throws -> [MTLBuffer]
    {
        var scratch: [MTLBuffer] = []
        var remaining = count
        repeat
        {
            let groups = (remaining + block - 1) / block
            scratch.append(try allocator.makeBuffer(length: max(groups, 1) * stride, memoryClass: .gpuOnly, label: label))
            remaining = groups
        } while remaining > 1
        return scratch
    }

    /// Scans `count` elements in `buffer` in place, with `scratch` from `makeScratch`. Binds buffers
    /// 0 to 2, which the caller rebinds after.
    static func encodeInclusive(_ buffer: MTLBuffer, count: Int, scratch: ArraySlice<MTLBuffer>,
                                encoder: MTLComputeCommandEncoder,
                                scan: MTLComputePipelineState, addOffsets: MTLComputePipelineState)
    {
        guard let sums = scratch.first else { return }
        let groups = (count + block - 1) / block
        var length = UInt32(count)
        let threadgroup = MTLSize(width: 256, height: 1, depth: 1)

        encoder.setComputePipelineState(scan)
        encoder.setBuffer(buffer, offset: 0, index: 0)
        encoder.setBuffer(sums, offset: 0, index: 1)
        encoder.setBytes(&length, length: 4, index: 2)
        encoder.dispatchThreadgroups(MTLSize(width: groups, height: 1, depth: 1), threadsPerThreadgroup: threadgroup)

        guard groups > 1 else { return }
        encodeInclusive(sums, count: groups, scratch: scratch.dropFirst(), encoder: encoder, scan: scan, addOffsets: addOffsets)

        encoder.setComputePipelineState(addOffsets)
        encoder.setBuffer(buffer, offset: 0, index: 0)
        encoder.setBuffer(sums, offset: 0, index: 1)
        encoder.setBytes(&length, length: 4, index: 2)
        encoder.dispatchThreadgroups(MTLSize(width: groups, height: 1, depth: 1), threadsPerThreadgroup: threadgroup)
    }
}
