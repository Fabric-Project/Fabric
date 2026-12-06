//
//  PointsSimplifyKernel.swift
//  Fabric
//

import Foundation
import Metal
import Satin

/// Douglas-Peucker on the GPU, every stroke at once, with no readback: which points to keep so each
/// stroke stays within a tolerance of its original, and the kept points' indices, packed, with a
/// GPU-written count.
///
/// Strokes come from `GPUStrokeMeasure`: they start at the first point and wherever `.strokeStart` is
/// nonzero. A closed stroke keeps its repeated last point, and its first and last coincide, so its
/// first split is the point furthest from its start.
///
/// The recursion runs breadth first, one level per pass. Each point not yet kept knows the kept points
/// either side of it, and per pass:
/// - **Measure**: its distance to the line between them; the furthest beyond tolerance is recorded,
///   per line, at the line's first point.
/// - **Choose**: the point at that furthest distance, the lowest index on a tie, is that line's split.
/// - **Split**: the split is kept, and the points either side of it take it as their new neighbour.
/// - **Reset**: the per-line records are cleared for the next pass.
///
/// Balanced strokes finish in about log₂ of their length passes; at most `maximumPasses` run, after
/// which every point still beyond tolerance of its line is kept too.
enum PointsSimplifyKernel
{
    static let maximumPasses = 32

    /// The kernels, in the order `Pipelines` takes them: the stroke measure's, then this one's, then
    /// the scan's.
    static let functionNames = GPUStrokeMeasure.functionNames + [
        "simplifyStartKernel", "simplifyMeasureKernel", "simplifyChooseKernel", "simplifySplitKernel", "simplifyResetKernel",
        "simplifyFinishKernel", "simplifyScatterKernel", "simplifyScan", "simplifyAddOffsets",
    ]

    struct Pipelines
    {
        let measure: GPUStrokeMeasure.Pipelines
        let start: MTLComputePipelineState
        let measureDistances: MTLComputePipelineState
        let choose: MTLComputePipelineState
        let split: MTLComputePipelineState
        let reset: MTLComputePipelineState
        let finish: MTLComputePipelineState
        let scatter: MTLComputePipelineState
        let scan: MTLComputePipelineState
        let addOffsets: MTLComputePipelineState

        /// The pipelines of `functionNames`, in that order; nil for another number.
        init?(_ pipelines: [MTLComputePipelineState])
        {
            let measureCount = GPUStrokeMeasure.functionNames.count
            guard pipelines.count == PointsSimplifyKernel.functionNames.count,
                  let measure = GPUStrokeMeasure.Pipelines(pipelines[0 ..< measureCount])
            else { return nil }
            self.measure = measure
            start = pipelines[measureCount]
            measureDistances = pipelines[measureCount + 1]
            choose = pipelines[measureCount + 2]
            split = pipelines[measureCount + 3]
            reset = pipelines[measureCount + 4]
            finish = pipelines[measureCount + 5]
            scatter = pipelines[measureCount + 6]
            scan = pipelines[measureCount + 7]
            addOffsets = pipelines[measureCount + 8]
        }
    }

    enum SimplifyError: Error
    {
        /// Positions aren't float32 with three or more components, or stroke starts aren't uint8.
        case unsupportedLayout(AttributeName)
    }

    /// Per point whether it's kept, as a Bool stream's uint8s, and the kept points' indices, packed,
    /// as an Int stream's int32s, with their count in `indexCount`.
    struct Result
    {
        let keep: MTLBuffer
        let indices: MTLBuffer
        let indexCount: MTLBuffer
    }

    private struct Uniforms
    {
        var pointCount: UInt32
        var hasGPUCount: UInt32
        var positionStride: UInt32
        var positionOffset: UInt32
        var tolerance: Float
        var reserved0: UInt32 = 0
        var reserved1: UInt32 = 0
        var reserved2: UInt32 = 0
    }

    /// Records the simplification of `points` into `commandBuffer`, or nil for no points.
    static func encode(points: Satin.Points, tolerance: Float, pipelines: Pipelines,
                       commandBuffer: MTLCommandBuffer, allocator: GPUAllocator) throws -> Result?
    {
        let pointCount = points.count
        guard pointCount >= 1 else { return nil }

        let position = points.position
        guard position.layout.scalar == .float32, position.layout.components >= 3,
              position.layout.byteStride % 4 == 0, position.layout.byteOffset % 4 == 0
        else { throw SimplifyError.unsupportedLayout(.position) }
        if let strokeStart = points.attribute(.strokeStart), strokeStart.layout.scalar != .uint8
        {
            throw SimplifyError.unsupportedLayout(.strokeStart)
        }

        let uintStride = MemoryLayout<UInt32>.stride
        let result = Result(keep: try allocator.makeBuffer(length: pointCount, memoryClass: .gpuOnly, label: "Points Simplify Keep"),
                            indices: try allocator.makeBuffer(length: pointCount * uintStride, memoryClass: .gpuOnly, label: "Points Simplify Indices"),
                            indexCount: try StreamList.makeCountBuffer(allocator: allocator, label: "Points Simplify Count"))
        // Per point, the kept points either side of it, and its distance to the line between them; per
        // line, at its first point, the furthest distance beyond tolerance and the point at it.
        let previous = try allocator.makeBuffer(length: pointCount * uintStride, memoryClass: .gpuOnly, label: "Points Simplify Previous")
        let next = try allocator.makeBuffer(length: pointCount * uintStride, memoryClass: .gpuOnly, label: "Points Simplify Next")
        let distances = try allocator.makeBuffer(length: pointCount * uintStride, memoryClass: .gpuOnly, label: "Points Simplify Distances")
        let furthest = try allocator.makeBuffer(length: pointCount * uintStride, memoryClass: .gpuOnly, label: "Points Simplify Furthest")
        let splits = try allocator.makeBuffer(length: pointCount * uintStride, memoryClass: .gpuOnly, label: "Points Simplify Splits")
        let places = try allocator.makeBuffer(length: pointCount * uintStride, memoryClass: .gpuOnly, label: "Points Simplify Places")
        let scanScratch = try StreamScan.makeScratch(count: pointCount, stride: uintStride, allocator: allocator, label: "Points Simplify Scan")

        var uniforms = Uniforms(pointCount: UInt32(pointCount),
                                hasGPUCount: points.drawArguments == nil ? 0 : 1,
                                positionStride: UInt32(position.layout.byteStride),
                                positionOffset: UInt32(position.layout.byteOffset),
                                tolerance: tolerance.isFinite ? max(tolerance, 0) : 0)

        guard let encoder = commandBuffer.makeComputeCommandEncoder() else
        {
            throw FabricError(.execution(.gpu), severity: .recoverable, message: "Unable to encode Points Simplify")
        }
        encoder.label = "Points Simplify"

        let measures: GPUStrokeMeasure.Measures?
        do
        {
            measures = try GPUStrokeMeasure.encode(points: points, closesAll: false, pipelines: pipelines.measure,
                                                   encoder: encoder, allocator: allocator)
        }
        catch
        {
            encoder.endEncoding()
            throw error
        }
        guard let measures else
        {
            encoder.endEncoding()
            return nil
        }

        // The measure and the scan bind their own buffers, so these are bound after each.
        func bindSimplify()
        {
            encoder.setBuffer(position.buffer, offset: 0, index: 0)
            encoder.setBuffer(measures.records, offset: 0, index: 1)
            encoder.setBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 2)
            // Unused inputs are bound to the positions, which the kernels never read as them.
            encoder.setBuffer(points.drawArguments?.buffer ?? position.buffer, offset: points.drawArguments?.offset ?? 0, index: 3)
            encoder.setBuffer(result.keep, offset: 0, index: 4)
            encoder.setBuffer(previous, offset: 0, index: 5)
            encoder.setBuffer(next, offset: 0, index: 6)
            encoder.setBuffer(distances, offset: 0, index: 7)
            encoder.setBuffer(furthest, offset: 0, index: 8)
            encoder.setBuffer(splits, offset: 0, index: 9)
            encoder.setBuffer(places, offset: 0, index: 10)
            encoder.setBuffer(result.indices, offset: 0, index: 11)
            encoder.setBuffer(result.indexCount, offset: 0, index: 12)
        }

        // A stroke of n points splits at most n - 2 times.
        let passes = min(maximumPasses, max(pointCount - 2, 0))
        bindSimplify()
        BaseGPUPointsNode.dispatchPerPoint(encoder, pipeline: pipelines.start, count: pointCount)
        for _ in 0 ..< passes
        {
            BaseGPUPointsNode.dispatchPerPoint(encoder, pipeline: pipelines.measureDistances, count: pointCount)
            BaseGPUPointsNode.dispatchPerPoint(encoder, pipeline: pipelines.choose, count: pointCount)
            BaseGPUPointsNode.dispatchPerPoint(encoder, pipeline: pipelines.split, count: pointCount)
            BaseGPUPointsNode.dispatchPerPoint(encoder, pipeline: pipelines.reset, count: pointCount)
        }
        BaseGPUPointsNode.dispatchPerPoint(encoder, pipeline: pipelines.finish, count: pointCount)
        StreamScan.encodeInclusive(places, count: pointCount, scratch: scanScratch[...], encoder: encoder,
                                   scan: pipelines.scan, addOffsets: pipelines.addOffsets)
        bindSimplify()
        BaseGPUPointsNode.dispatchPerPoint(encoder, pipeline: pipelines.scatter, count: pointCount)
        encoder.endEncoding()
        return result
    }

    static let source = GPUStrokeMeasure.source + "\n" + """
    #include <metal_stdlib>
    using namespace metal;

    \(StreamList.writeCountHelper)

    struct SimplifyUniforms {
        uint pointCount;
        uint hasGPUCount;
        uint positionStride;
        uint positionOffset;
        float tolerance;
        uint reserved0;
        uint reserved1;
        uint reserved2;
    };

    #define SIMPLIFY_PARAMETERS \\
        device const uchar *positionData [[buffer(0)]], \\
        device const StrokeStrip *records [[buffer(1)]], \\
        constant SimplifyUniforms &u [[buffer(2)]], \\
        device const uint *gpuCount [[buffer(3)]], \\
        device uchar *keep [[buffer(4)]], \\
        device uint *previous [[buffer(5)]], \\
        device uint *next [[buffer(6)]], \\
        device float *distances [[buffer(7)]], \\
        device atomic_uint *furthest [[buffer(8)]], \\
        device atomic_uint *splits [[buffer(9)]], \\
        device uint *places [[buffer(10)]], \\
        device int *indices [[buffer(11)]], \\
        device uint *indexCount [[buffer(12)]], \\
        uint id [[thread_position_in_grid]]

    static float3 simplifyPosition(device const uchar *data, constant SimplifyUniforms &u, uint index) {
        return strokePosition(data, u.positionOffset, u.positionStride, index);
    }

    // The distance from `p` to the segment from `a` to `b`, or to `a` where they coincide, as they do
    // across a whole closed stroke.
    static float simplifyDistance(float3 p, float3 a, float3 b) {
        const float3 along = b - a;
        const float lengthSquared = dot(along, along);
        const float t = lengthSquared > 0.0 ? clamp(dot(p - a, along) / lengthSquared, 0.0, 1.0) : 0.0;
        return distance(p, a + t * along);
    }

    // Whether point `id` is valid, in a stroke, and not yet kept: one the passes still place.
    static bool simplifyPending(uint id, constant SimplifyUniforms &u, device const uint *gpuCount,
                                device const uchar *keep, device const uint *previous) {
        if (id >= strokeActiveCount(u.hasGPUCount, u.pointCount, gpuCount)) { return false; }
        return keep[id] == 0 && previous[id] != STROKE_NONE;
    }

    static float simplifyLineDistance(uint id, device const uchar *positionData, constant SimplifyUniforms &u,
                                      device const uint *previous, device const uint *next) {
        return simplifyDistance(simplifyPosition(positionData, u, id),
                                simplifyPosition(positionData, u, previous[id]),
                                simplifyPosition(positionData, u, next[id]));
    }

    // Each stroke keeps its first and last point, a closed stroke's repeat included, and every point
    // between lies on the line joining them.
    kernel void simplifyStartKernel(SIMPLIFY_PARAMETERS) {
        if (id >= u.pointCount) { return; }
        atomic_store_explicit(&furthest[id], 0u, memory_order_relaxed);
        atomic_store_explicit(&splits[id], STROKE_NONE, memory_order_relaxed);
        const StrokeStrip strip = records[id];
        const uint last = strip.start + strip.count - 1 + (strip.closed != 0 ? 1u : 0u);
        if (id >= strokeActiveCount(u.hasGPUCount, u.pointCount, gpuCount) || strip.count == 0 || id < strip.start || id > last) {
            keep[id] = 0;
            previous[id] = STROKE_NONE;
            next[id] = STROKE_NONE;
            return;
        }
        keep[id] = id == strip.start || id == last ? 1 : 0;
        previous[id] = strip.start;
        next[id] = last;
    }

    // Each line's furthest distance beyond tolerance, recorded at its first point. Distances are never
    // negative, so their bits order as they do.
    kernel void simplifyMeasureKernel(SIMPLIFY_PARAMETERS) {
        if (!simplifyPending(id, u, gpuCount, keep, previous)) { return; }
        const float d = simplifyLineDistance(id, positionData, u, previous, next);
        distances[id] = d;
        if (d > u.tolerance) {
            atomic_fetch_max_explicit(&furthest[previous[id]], as_type<uint>(d), memory_order_relaxed);
        }
    }

    // The point at its line's furthest distance, the lowest index on a tie, is the line's split.
    kernel void simplifyChooseKernel(SIMPLIFY_PARAMETERS) {
        if (!simplifyPending(id, u, gpuCount, keep, previous)) { return; }
        const float d = distances[id];
        const uint line = previous[id];
        if (d > u.tolerance && as_type<uint>(d) == atomic_load_explicit(&furthest[line], memory_order_relaxed)) {
            atomic_fetch_min_explicit(&splits[line], id, memory_order_relaxed);
        }
    }

    // A line's split is kept, and splits the line for the points either side of it.
    kernel void simplifySplitKernel(SIMPLIFY_PARAMETERS) {
        if (!simplifyPending(id, u, gpuCount, keep, previous)) { return; }
        const uint split = atomic_load_explicit(&splits[previous[id]], memory_order_relaxed);
        if (split == STROKE_NONE) { return; }
        if (id == split) {
            keep[id] = 1;
        } else if (id < split) {
            next[id] = split;
        } else {
            previous[id] = split;
        }
    }

    kernel void simplifyResetKernel(SIMPLIFY_PARAMETERS) {
        if (id >= u.pointCount) { return; }
        atomic_store_explicit(&furthest[id], 0u, memory_order_relaxed);
        atomic_store_explicit(&splits[id], STROKE_NONE, memory_order_relaxed);
    }

    // Keeps any point still beyond tolerance of its line, which only a stroke the passes ran out on
    // has, and flags each kept point for the scan.
    kernel void simplifyFinishKernel(SIMPLIFY_PARAMETERS) {
        if (id >= u.pointCount) { return; }
        if (simplifyPending(id, u, gpuCount, keep, previous)
            && simplifyLineDistance(id, positionData, u, previous, next) > u.tolerance) {
            keep[id] = 1;
        }
        places[id] = keep[id] != 0 ? 1u : 0u;
    }

    // Writes each kept point's index at its place; the last thread writes the count.
    kernel void simplifyScatterKernel(SIMPLIFY_PARAMETERS) {
        if (id >= u.pointCount) { return; }
        const uint inclusive = places[id];
        const uint before = id > 0 ? places[id - 1] : 0u;
        if (id == u.pointCount - 1) { fabricWriteCount(indexCount, inclusive); }
        if (inclusive != before) { indices[inclusive - 1] = int(id); }
    }

    \(StreamScan.source(type: "uint", scanName: "simplifyScan", addOffsetsName: "simplifyAddOffsets"))
    """
}
