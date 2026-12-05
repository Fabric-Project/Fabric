//
//  GPURadixSort.swift
//  Fabric
//

import Foundation
import Metal

/// Orders indices by UInt32 keys on the GPU: a stable least-significant-digit radix sort of (key,
/// index) pairs, 8 bits per pass, 4 passes, writing the indices of the keys in ascending order.
/// Equal keys keep their input order, so a caller can sort a tail of unused records last by giving
/// them the largest key. Used by Stream Sort and by plugins, such as Splat's depth sort, that make
/// their own keys.
///
/// Each pass:
///   1. a per-block histogram of the pass's digit, written digit-major, so one exclusive scan
///      gives every block its first output slot for every digit;
///   2. that scan, in two levels;
///   3. a scatter of each block's pairs to their slots, ranked within a SIMD group by ballot.
///
/// The scratch buffers use Metal's automatic hazard tracking, so a sort encoded while an earlier
/// one runs waits for it; one sorter serves every sort of a node. Assumes 32-wide SIMD groups,
/// which every Apple GPU has; `init` checks.
public final class GPURadixSort
{
    static let threads = 256
    static let itemsPerThread = 16
    static let blockElements = threads * itemsPerThread
    static let radix = 256
    static let scanBlock = threads * 4
    /// Two scan levels cover `radix * blocks <= scanBlock²`.
    public static let maxCount = (scanBlock * scanBlock / radix) * blockElements

    public enum SortError: Error, CustomStringConvertible
    {
        case missingFunction(String)
        case unsupportedSIMDWidth(Int)
        case outOfMemory
        case noEncoder

        public var description: String
        {
            switch self
            {
            case .missingFunction(let name): return "The radix sort has no \(name)"
            case .unsupportedSIMDWidth(let width): return "Sorting needs 32-wide SIMD groups; this GPU has \(width)"
            case .outOfMemory: return "Could not allocate the sort's buffers"
            case .noEncoder: return "Unable to encode the sort"
            }
        }
    }

    private struct Uniforms
    {
        var count: UInt32
        var blockCount: UInt32
        var shift: UInt32
        var writeKeys: UInt32
        var seedValues: UInt32
        var reserved0: UInt32 = 0
        var reserved1: UInt32 = 0
        var reserved2: UInt32 = 0
    }

    public let device: MTLDevice
    private let histogramPipeline: MTLComputePipelineState
    private let scanPipeline: MTLComputePipelineState
    private let addOffsetsPipeline: MTLComputePipelineState
    private let scatterPipeline: MTLComputePipelineState

    private var capacity = 0
    private var keys: MTLBuffer?
    private var values: MTLBuffer?
    private var keysAlternate: MTLBuffer?
    private var valuesAlternate: MTLBuffer?
    private var counts: MTLBuffer?
    private var blockSums: MTLBuffer?
    private var blockSumsTotal: MTLBuffer?

    /// Compiles the sort's kernels, blocking: make one where a node is enabled, never in `execute`.
    public init(device: MTLDevice) throws
    {
        self.device = device
        let library = try device.makeLibrary(source: Self.source, options: nil)
        func pipeline(_ name: String) throws -> MTLComputePipelineState
        {
            guard let function = library.makeFunction(name: name) else { throw SortError.missingFunction(name) }
            return try device.makeComputePipelineState(function: function)
        }
        histogramPipeline = try pipeline("fabricRadixHistogram")
        scanPipeline = try pipeline("fabricRadixScanBlocks")
        addOffsetsPipeline = try pipeline("fabricRadixScanAddOffsets")
        scatterPipeline = try pipeline("fabricRadixScatter")
        guard scatterPipeline.threadExecutionWidth == 32 else
        {
            throw SortError.unsupportedSIMDWidth(scatterPipeline.threadExecutionWidth)
        }
    }

    /// Encodes a sort of the first `count` UInt32 keys in `keys` (from `keysOffset`), writing the
    /// indices 0 ..< count in ascending key order as UInt32s to `output` (from `outputOffset`),
    /// which holds at least `count`. `keys` is only read. Counts past `maxCount` are clamped.
    public func encode(commandBuffer: MTLCommandBuffer, keys inputKeys: MTLBuffer, keysOffset: Int = 0, count requestedCount: Int,
                       output: MTLBuffer, outputOffset: Int = 0) throws
    {
        let count = min(requestedCount, Self.maxCount)
        guard count > 0 else { return }
        try reserve(count)
        guard let keys, let values, let keysAlternate, let valuesAlternate, let counts, let blockSums, let blockSumsTotal else { return }
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else { throw SortError.noEncoder }
        encoder.label = "Radix Sort"

        let blockCount = (count + Self.blockElements - 1) / Self.blockElements
        let countsLength = Self.radix * blockCount
        let scanGroups = (countsLength + Self.scanBlock - 1) / Self.scanBlock
        let groups = MTLSize(width: blockCount, height: 1, depth: 1)
        let threadgroup = MTLSize(width: Self.threads, height: 1, depth: 1)
        var uniforms = Uniforms(count: UInt32(count), blockCount: UInt32(blockCount), shift: 0, writeKeys: 1, seedValues: 1)

        // The first pass reads the caller's keys and makes the indices; the rest alternate between
        // the sorter's own buffers; the last writes the indices to the caller's output.
        var source = (keys: inputKeys, keysOffset: keysOffset, values: values)
        var destination = (keys: keys, values: valuesAlternate)
        var spare = (keys: keysAlternate, values: values)

        for pass in 0 ..< 4
        {
            uniforms.shift = UInt32(pass * 8)
            uniforms.writeKeys = pass == 3 ? 0 : 1
            uniforms.seedValues = pass == 0 ? 1 : 0

            encoder.setComputePipelineState(histogramPipeline)
            encoder.setBuffer(source.keys, offset: source.keysOffset, index: 0)
            encoder.setBuffer(counts, offset: 0, index: 1)
            encoder.setBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 2)
            encoder.dispatchThreadgroups(groups, threadsPerThreadgroup: threadgroup)

            // Exclusive scan of the digit-major counts: per block of the counts, then the blocks'
            // totals in one threadgroup, then each block's offset added back.
            var length = UInt32(countsLength)
            encoder.setComputePipelineState(scanPipeline)
            encoder.setBuffer(counts, offset: 0, index: 0)
            encoder.setBuffer(blockSums, offset: 0, index: 1)
            encoder.setBytes(&length, length: MemoryLayout<UInt32>.stride, index: 2)
            encoder.dispatchThreadgroups(MTLSize(width: scanGroups, height: 1, depth: 1), threadsPerThreadgroup: threadgroup)

            var sumsLength = UInt32(scanGroups)
            encoder.setBuffer(blockSums, offset: 0, index: 0)
            encoder.setBuffer(blockSumsTotal, offset: 0, index: 1)
            encoder.setBytes(&sumsLength, length: MemoryLayout<UInt32>.stride, index: 2)
            encoder.dispatchThreadgroups(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: threadgroup)

            encoder.setComputePipelineState(addOffsetsPipeline)
            encoder.setBuffer(counts, offset: 0, index: 0)
            encoder.setBuffer(blockSums, offset: 0, index: 1)
            encoder.setBytes(&length, length: MemoryLayout<UInt32>.stride, index: 2)
            encoder.dispatchThreadgroups(MTLSize(width: scanGroups, height: 1, depth: 1), threadsPerThreadgroup: threadgroup)

            encoder.setComputePipelineState(scatterPipeline)
            encoder.setBuffer(source.keys, offset: source.keysOffset, index: 0)
            encoder.setBuffer(source.values, offset: 0, index: 1)
            encoder.setBuffer(destination.keys, offset: 0, index: 2)
            encoder.setBuffer(pass == 3 ? output : destination.values, offset: pass == 3 ? outputOffset : 0, index: 3)
            encoder.setBuffer(counts, offset: 0, index: 4)
            encoder.setBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 5)
            encoder.dispatchThreadgroups(groups, threadsPerThreadgroup: threadgroup)

            let written = (keys: destination.keys, keysOffset: 0, values: destination.values)
            destination = spare
            spare = (keys: written.keys, values: written.values)
            source = written
        }

        encoder.endEncoding()
    }

    private func reserve(_ count: Int) throws
    {
        guard count > capacity else { return }
        // Grow with headroom so a stream that grows a little doesn't reallocate every frame.
        let newCapacity = max(count, capacity + capacity / 2)
        let blockCount = (newCapacity + Self.blockElements - 1) / Self.blockElements
        let countsLength = Self.radix * blockCount
        let scanGroups = (countsLength + Self.scanBlock - 1) / Self.scanBlock

        func make(_ length: Int, _ label: String) throws -> MTLBuffer
        {
            guard let buffer = device.makeBuffer(length: max(length, 16), options: .storageModePrivate) else { throw SortError.outOfMemory }
            buffer.label = label
            return buffer
        }

        let indexLength = newCapacity * MemoryLayout<UInt32>.stride
        keys = try make(indexLength, "Radix Sort Keys")
        values = try make(indexLength, "Radix Sort Indices")
        keysAlternate = try make(indexLength, "Radix Sort Keys Alternate")
        valuesAlternate = try make(indexLength, "Radix Sort Indices Alternate")
        counts = try make(countsLength * MemoryLayout<UInt32>.stride, "Radix Sort Counts")
        blockSums = try make(scanGroups * MemoryLayout<UInt32>.stride, "Radix Sort Block Sums")
        blockSumsTotal = try make(MemoryLayout<UInt32>.stride, "Radix Sort Total")
        capacity = newCapacity
    }

    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    #define THREADS 256
    #define SIMD_WIDTH 32
    #define SIMD_GROUPS (THREADS / SIMD_WIDTH)
    #define ITEMS_PER_THREAD 16
    #define BLOCK_ELEMENTS (THREADS * ITEMS_PER_THREAD)
    #define RADIX 256
    #define SCAN_ITEMS_PER_THREAD 4
    #define SCAN_BLOCK (THREADS * SCAN_ITEMS_PER_THREAD)

    struct FabricRadixUniforms {
        uint count;
        uint blockCount;
        uint shift;      // the pass's digit: (key >> shift) & 0xFF
        uint writeKeys;  // 0 on the last pass: nobody reads its keys
        uint seedValues; // 1 on the first pass: each key's index is its value
        uint reserved0;
        uint reserved1;
        uint reserved2;
    };

    kernel void fabricRadixHistogram(device const uint *keys [[buffer(0)]],
                                     device uint *counts [[buffer(1)]],
                                     constant FabricRadixUniforms &u [[buffer(2)]],
                                     uint block [[threadgroup_position_in_grid]],
                                     uint t [[thread_index_in_threadgroup]]) {
        threadgroup atomic_uint histogram[RADIX];
        atomic_store_explicit(&histogram[t], 0u, memory_order_relaxed);
        threadgroup_barrier(mem_flags::mem_threadgroup);

        const uint base = block * BLOCK_ELEMENTS;
        for (uint i = 0; i < ITEMS_PER_THREAD; ++i) {
            const uint index = base + i * THREADS + t;
            if (index < u.count) {
                const uint digit = (keys[index] >> u.shift) & 0xFFu;
                atomic_fetch_add_explicit(&histogram[digit], 1u, memory_order_relaxed);
            }
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);
        counts[t * u.blockCount + block] = atomic_load_explicit(&histogram[t], memory_order_relaxed);
    }

    // Exclusive scan of `value` over the threadgroup; `total` gets the sum of every thread's value.
    static uint fabricThreadgroupExclusiveScan(uint value, threadgroup uint *simdTotals, uint lane, uint simdGroup, thread uint &total) {
        const uint prefix = simd_prefix_exclusive_sum(value);
        const uint simdTotal = simd_sum(value);
        if (lane == 0) { simdTotals[simdGroup] = simdTotal; }
        threadgroup_barrier(mem_flags::mem_threadgroup);

        if (simdGroup == 0) {
            const uint groupTotal = lane < SIMD_GROUPS ? simdTotals[lane] : 0u;
            const uint groupPrefix = simd_prefix_exclusive_sum(groupTotal);
            const uint all = simd_sum(groupTotal);
            if (lane < SIMD_GROUPS) { simdTotals[lane] = groupPrefix; }
            if (lane == 0) { simdTotals[SIMD_GROUPS] = all; }
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);

        total = simdTotals[SIMD_GROUPS];
        const uint result = simdTotals[simdGroup] + prefix;
        threadgroup_barrier(mem_flags::mem_threadgroup);
        return result;
    }

    // Exclusive scan of `length` values in place, SCAN_BLOCK per threadgroup; each total to `blockSums`.
    kernel void fabricRadixScanBlocks(device uint *data [[buffer(0)]],
                                      device uint *blockSums [[buffer(1)]],
                                      constant uint &length [[buffer(2)]],
                                      uint block [[threadgroup_position_in_grid]],
                                      uint t [[thread_index_in_threadgroup]],
                                      uint lane [[thread_index_in_simdgroup]],
                                      uint simdGroup [[simdgroup_index_in_threadgroup]]) {
        threadgroup uint simdTotals[SIMD_GROUPS + 1];
        const uint base = block * SCAN_BLOCK + t * SCAN_ITEMS_PER_THREAD;
        uint items[SCAN_ITEMS_PER_THREAD];
        uint sum = 0;
        for (uint i = 0; i < SCAN_ITEMS_PER_THREAD; ++i) {
            const uint index = base + i;
            items[i] = index < length ? data[index] : 0u;
            sum += items[i];
        }
        uint total;
        uint running = fabricThreadgroupExclusiveScan(sum, simdTotals, lane, simdGroup, total);
        for (uint i = 0; i < SCAN_ITEMS_PER_THREAD; ++i) {
            const uint index = base + i;
            if (index < length) { data[index] = running; }
            running += items[i];
        }
        if (t == 0) { blockSums[block] = total; }
    }

    // Adds each block's scanned offset to its values.
    kernel void fabricRadixScanAddOffsets(device uint *data [[buffer(0)]],
                                          device const uint *blockOffsets [[buffer(1)]],
                                          constant uint &length [[buffer(2)]],
                                          uint block [[threadgroup_position_in_grid]],
                                          uint t [[thread_index_in_threadgroup]]) {
        const uint offset = blockOffsets[block];
        const uint base = block * SCAN_BLOCK + t * SCAN_ITEMS_PER_THREAD;
        for (uint i = 0; i < SCAN_ITEMS_PER_THREAD; ++i) {
            const uint index = base + i;
            if (index < length) { data[index] += offset; }
        }
    }

    kernel void fabricRadixScatter(device const uint *keysIn [[buffer(0)]],
                                   device const uint *valuesIn [[buffer(1)]],
                                   device uint *keysOut [[buffer(2)]],
                                   device uint *valuesOut [[buffer(3)]],
                                   device const uint *offsets [[buffer(4)]],
                                   constant FabricRadixUniforms &u [[buffer(5)]],
                                   uint block [[threadgroup_position_in_grid]],
                                   uint t [[thread_index_in_threadgroup]],
                                   uint lane [[thread_index_in_simdgroup]],
                                   uint simdGroup [[simdgroup_index_in_threadgroup]]) {
        // The next free slot for each digit in this block.
        threadgroup uint digitBase[RADIX];
        // Per round: each SIMD group's count per digit, then its first slot per digit.
        threadgroup uint simdSlots[SIMD_GROUPS][RADIX];

        digitBase[t] = offsets[t * u.blockCount + block];

        const ulong lowerLanes = (1ul << lane) - 1ul;
        // The lanes that exist: simd_ballot is 64 bits wide but a SIMD group here has 32 lanes.
        const ulong activeLanes = ulong(simd_vote::vote_t(simd_ballot(true)));
        const uint base = block * BLOCK_ELEMENTS;

        // Rounds in element order, SIMD groups in thread order, lanes in lane order: equal digits
        // keep their input order.
        for (uint round = 0; round < ITEMS_PER_THREAD; ++round) {
            for (uint s = 0; s < SIMD_GROUPS; ++s) { simdSlots[s][t] = 0; }
            threadgroup_barrier(mem_flags::mem_threadgroup);

            const uint index = base + round * THREADS + t;
            const bool valid = index < u.count;
            const uint key = valid ? keysIn[index] : 0xFFFFFFFFu;
            // 256 marks an empty slot past the end, so it never matches a real digit.
            const uint digit = valid ? ((key >> u.shift) & 0xFFu) : 256u;

            // The lanes holding the same digit: match all 9 bits by ballot.
            ulong peers = activeLanes;
            for (uint bit = 0; bit < 9; ++bit) {
                const bool set = (digit >> bit) & 1u;
                const ulong vote = ulong(simd_vote::vote_t(simd_ballot(set)));
                peers &= set ? vote : ~vote;
            }
            const uint rank = popcount(peers & lowerLanes);
            if (valid && rank == 0) { simdSlots[simdGroup][digit] = popcount(peers); }
            threadgroup_barrier(mem_flags::mem_threadgroup);

            // Thread t owns digit t: turn counts into first slots, SIMD group by SIMD group.
            uint next = digitBase[t];
            for (uint s = 0; s < SIMD_GROUPS; ++s) {
                const uint simdCount = simdSlots[s][t];
                simdSlots[s][t] = next;
                next += simdCount;
            }
            digitBase[t] = next;
            threadgroup_barrier(mem_flags::mem_threadgroup);

            if (valid) {
                const uint destination = simdSlots[simdGroup][digit] + rank;
                if (u.writeKeys != 0) { keysOut[destination] = key; }
                valuesOut[destination] = u.seedValues != 0 ? index : valuesIn[index];
            }
            threadgroup_barrier(mem_flags::mem_threadgroup);
        }
    }
    """
}
