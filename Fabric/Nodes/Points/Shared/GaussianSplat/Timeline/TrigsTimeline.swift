//
//  TrigsTimeline.swift
//  Fabric
//

import Accelerate
import Foundation
import Metal
import Satin
import simd

/// One clip of a .trigsbin in GPU memory, ready to evaluate at any time within it. Rows run static
/// Gaussians first, then dynamic ones; the motion parameters cover the dynamic rows only.
///
/// What doesn't change over time is prepared once here: linear scales, base color and opacity, and
/// SH, oriented and cut to the requested degree. Evaluation then writes only positions, rotations
/// and colors each frame.
final class TrigsClipSegment: SplatSegment, @unchecked Sendable
{
    let clipIndex: Int
    let count: Int
    let staticCount: Int
    let dynamicCount: Int
    /// Seconds from the timeline's start to this clip's time zero.
    let timeOrigin: Double
    let shDegree: Int

    /// float32 × 3 per row, packed, as stored (before orientation).
    let means: MTLBuffer
    /// float32 × 4 per row, w x y z, as stored.
    let quats: MTLBuffer
    /// float32 × 4 per row: view-independent rgb from the SH DC term, and sigmoid opacity.
    let baseColors: MTLBuffer
    /// float32, 29 per dynamic row in planes: times, log durations, anchors, then the six zeta
    /// vectors (base r, base t, c0 r, c0 t, c1 r, c1 t, c2 r, c2 t).
    let motion: MTLBuffer?
    /// Linear scales, float32 × 3 packed: the Points' scale attribute, the same every frame.
    let scales: PublishedAttribute
    /// SH beyond DC, one record of half RGB triples per splat: the Points' sh attribute, the same
    /// every frame, or nil at degree 0.
    let sh: PublishedAttribute?

    let byteSize: Int

    init(clipIndex: Int, count: Int, staticCount: Int, dynamicCount: Int, timeOrigin: Double, shDegree: Int,
         means: MTLBuffer, quats: MTLBuffer, baseColors: MTLBuffer, motion: MTLBuffer?, scales: PublishedAttribute,
         sh: PublishedAttribute?)
    {
        self.clipIndex = clipIndex
        self.count = count
        self.staticCount = staticCount
        self.dynamicCount = dynamicCount
        self.timeOrigin = timeOrigin
        self.shDegree = shDegree
        self.means = means
        self.quats = quats
        self.baseColors = baseColors
        self.motion = motion
        self.scales = scales
        self.sh = sh
        self.byteSize = [means, quats, baseColors, scales.buffer].reduce(0) { $0 + $1.length } + (motion?.length ?? 0) + (sh?.buffer.length ?? 0)
    }

    /// The motion planes, in the order the kernel reads them.
    static let motionPlanes: [(key: String, components: Int)] = [
        ("times", 1), ("log_durations", 1), ("anchors", 3),
        ("zeta_base_r", 3), ("zeta_base_t", 3), ("zeta_c0_r", 3), ("zeta_c0_t", 3),
        ("zeta_c1_r", 3), ("zeta_c1_t", 3), ("zeta_c2_r", 3), ("zeta_c2_t", 3),
    ]
    static let motionFloatsPerRow = 29

    // MARK: Loading

    /// Where clip `index`'s Gaussians sit, as stored, each at the middle of its own time.
    static func means(file: TrigsbinFile, index: Int) throws -> [Float]
    {
        let clip = file.clips[index]
        let reader = try TensorReader(url: file.url)
        var means: [Float] = []
        for (tensors, rows) in [(clip.staticTensors, clip.staticCount), (clip.dynamic, clip.dynamicCount)] where rows > 0
        {
            guard let tensor = tensors["means"], tensor.rows == rows, tensor.valuesPerRow == 3 else { throw TrigsbinError.badManifest("no means") }
            var values = [Float](repeating: 0, count: rows * 3)
            try values.withUnsafeMutableBufferPointer { try reader.readFloats(tensor, into: $0.baseAddress!) }
            means += values
        }
        return means
    }

    /// Reads clip `index` of `file` by offset into new buffers on `device`.
    static func load(file: TrigsbinFile, index: Int, device: MTLDevice, flipYZ: Bool, maxSHDegree: Int,
                     fitScale: Float = 1) throws -> TrigsClipSegment
    {
        let clip = file.clips[index]
        let reader = try TensorReader(url: file.url)
        let count = clip.count
        let groups: [(tensors: [String: TrigsbinFile.Tensor], rows: Int, firstRow: Int)] = [
            (clip.staticTensors, clip.staticCount, 0),
            (clip.dynamic, clip.dynamicCount, clip.staticCount),
        ].filter { $0.rows > 0 }

        func buffer(_ length: Int, _ label: String) throws -> MTLBuffer
        {
            guard let buffer = device.makeBuffer(length: max(length, 16), options: .storageModeShared) else
            {
                throw SplatPublishError.outOfMemory(label)
            }
            buffer.label = label
            return buffer
        }

        /// Reads `key` of every group as float32 rows of `components`, one after another into `destination`.
        func readRows(_ key: String, components: Int, into destination: UnsafeMutablePointer<Float>) throws
        {
            for group in groups
            {
                guard let tensor = group.tensors[key] else { throw TrigsbinError.badManifest("no \(key)") }
                guard tensor.rows == group.rows, tensor.valuesPerRow == components else
                {
                    throw TrigsbinError.badManifest("\(key) has shape \(tensor.shape)")
                }
                try reader.readFloats(tensor, into: destination + group.firstRow * components)
            }
        }

        let means = try buffer(count * 12, "TRiGS Means")
        try readRows("means", components: 3, into: means.contents().assumingMemoryBound(to: Float.self))
        let quats = try buffer(count * 16, "TRiGS Rotations")
        try readRows("quats", components: 4, into: quats.contents().assumingMemoryBound(to: Float.self))

        // Linear scales.
        let scaleBuffer = try buffer(count * 12, "TRiGS Scales")
        let scaleValues = scaleBuffer.contents().assumingMemoryBound(to: Float.self)
        try readRows("scales", components: 3, into: scaleValues)
        var scaleCount = Int32(count * 3)
        vvexpf(scaleValues, scaleValues, &scaleCount)
        for i in 0 ..< count * 3 { scaleValues[i] *= fitScale }
        let scales = PublishedAttribute(adopting: scaleBuffer,
                                        layout: AttributeLayout(scalar: .float32, components: 3, byteOffset: 0, byteStride: 12),
                                        count: count)

        // Base color and opacity.
        let baseColors = try buffer(count * 16, "TRiGS Colors")
        do
        {
            var dc = [Float](repeating: 0, count: count * 3)
            var opacity = [Float](repeating: 0, count: count)
            try dc.withUnsafeMutableBufferPointer { try readRows("sh0", components: 3, into: $0.baseAddress!) }
            try opacity.withUnsafeMutableBufferPointer { try readRows("opacities", components: 1, into: $0.baseAddress!) }
            let colors = baseColors.contents().assumingMemoryBound(to: Float.self)
            for row in 0 ..< count
            {
                colors[row * 4 + 0] = 0.5 + shC0 * dc[row * 3 + 0]
                colors[row * 4 + 1] = 0.5 + shC0 * dc[row * 3 + 1]
                colors[row * 4 + 2] = 0.5 + shC0 * dc[row * 3 + 2]
                colors[row * 4 + 3] = sigmoid(opacity[row])
            }
        }

        // Motion, dynamic rows only, plane by plane.
        var motion: MTLBuffer?
        if clip.dynamicCount > 0
        {
            let rows = clip.dynamicCount
            let buffer = try buffer(rows * motionFloatsPerRow * 4, "TRiGS Motion")
            var plane = buffer.contents().assumingMemoryBound(to: Float.self)
            for (key, components) in motionPlanes
            {
                guard let tensor = clip.dynamic[key], tensor.rows == rows, tensor.valuesPerRow == components else
                {
                    throw TrigsbinError.badManifest("\(key) doesn't match the dynamic rows")
                }
                try reader.readFloats(tensor, into: plane)
                plane += rows * components
            }
            motion = buffer
        }

        // SH beyond DC: half RGB, cut to the degree asked for, flipped with the orientation.
        let fileCoefficients = clip.shCoefficients
        let shDegree = min(SplatScene.shDegree(forCoefficients: fileCoefficients), max(0, maxSHDegree))
        let coefficients = SplatScene.shCoefficients(forDegree: shDegree)
        var sh: PublishedAttribute?
        if coefficients > 0
        {
            let shBuffer = try buffer(count * coefficients * 6, "TRiGS SH")
            let destination = shBuffer.contents().assumingMemoryBound(to: UInt16.self)
            for group in groups
            {
                guard let tensor = group.tensors["shN"], tensor.rows == group.rows else { throw TrigsbinError.badManifest("no shN") }
                let groupCoefficients = tensor.shape.count > 1 ? tensor.shape[1] : 0
                var halves = try reader.readHalves(tensor)
                let kept = min(coefficients, groupCoefficients)
                let rowStart = destination + group.firstRow * coefficients * 3
                halves.withUnsafeMutableBufferPointer { source in
                    for row in 0 ..< group.rows
                    {
                        let from = source.baseAddress! + row * groupCoefficients * 3
                        let to = rowStart + row * coefficients * 3
                        to.update(from: from, count: kept * 3)
                        if kept < coefficients { (to + kept * 3).update(repeating: 0, count: (coefficients - kept) * 3) }
                    }
                }
            }
            if flipYZ
            {
                for row in 0 ..< count
                {
                    for k in 0 ..< coefficients where shFlipYZSigns[k] < 0
                    {
                        let base = (row * coefficients + k) * 3
                        destination[base] ^= 0x8000
                        destination[base + 1] ^= 0x8000
                        destination[base + 2] ^= 0x8000
                    }
                }
            }
            sh = SplatPoints.shAttribute(shBuffer, coefficients: coefficients, count: count)
        }

        return TrigsClipSegment(clipIndex: index, count: count, staticCount: clip.staticCount, dynamicCount: clip.dynamicCount,
                                timeOrigin: clip.timeOrigin, shDegree: shDegree, means: means, quats: quats, baseColors: baseColors,
                                motion: motion, scales: scales, sh: sh)
    }
}

/// Reads tensors by offset with `pread`, converting half floats.
private final class TensorReader
{
    private let descriptor: Int32

    init(url: URL) throws
    {
        descriptor = open(url.path, O_RDONLY)
        guard descriptor >= 0 else { throw CocoaError(.fileReadNoSuchFile, userInfo: [NSFilePathErrorKey: url.path]) }
        // Read once, front to back: no use caching it twice.
        _ = fcntl(descriptor, F_NOCACHE, 1)
    }

    deinit
    {
        close(descriptor)
    }

    /// `length` bytes at `offset` into `destination`.
    func read(_ tensor: TrigsbinFile.Tensor, into destination: UnsafeMutableRawPointer) throws
    {
        var done = 0
        while done < tensor.length
        {
            try Task.checkCancellation()
            let chunk = min(tensor.length - done, 64 << 20)
            let result = pread(descriptor, destination + done, chunk, off_t(tensor.offset + done))
            guard result > 0 else { throw TrigsbinError.shortRead("a tensor at \(tensor.offset)") }
            done += result
        }
    }

    /// The tensor as float32, written to `destination`.
    func readFloats(_ tensor: TrigsbinFile.Tensor, into destination: UnsafeMutablePointer<Float>)  throws
    {
        let values = tensor.rows * tensor.valuesPerRow
        guard tensor.length >= values * tensor.dtype.byteSize else { throw TrigsbinError.badManifest("a tensor is shorter than its shape") }
        switch tensor.dtype
        {
        case .float32:
            try read(tensor, into: UnsafeMutableRawPointer(destination))
        case .float16:
            var halves = [UInt16](repeating: 0, count: values)
            try halves.withUnsafeMutableBytes { try read(tensor, into: $0.baseAddress!) }
            halves.withUnsafeMutableBufferPointer { source in
                var from = vImage_Buffer(data: source.baseAddress, height: 1, width: vImagePixelCount(values), rowBytes: values * 2)
                var to = vImage_Buffer(data: destination, height: 1, width: vImagePixelCount(values), rowBytes: values * 4)
                _ = vImageConvert_Planar16FtoPlanarF(&from, &to, vImage_Flags(kvImageNoFlags))
            }
        case .uint8:
            throw TrigsbinError.badManifest("a float tensor is stored as bytes")
        }
    }

    /// The tensor as half-float bit patterns.
    func readHalves(_ tensor: TrigsbinFile.Tensor) throws -> [UInt16]
    {
        let values = tensor.rows * tensor.valuesPerRow
        var halves = [UInt16](repeating: 0, count: values)
        switch tensor.dtype
        {
        case .float16:
            try halves.withUnsafeMutableBytes { try read(tensor, into: $0.baseAddress!) }
        case .float32:
            var floats = [Float](repeating: 0, count: values)
            try floats.withUnsafeMutableBufferPointer { try readFloats(tensor, into: $0.baseAddress!) }
            floats.withUnsafeMutableBufferPointer { source in
                halves.withUnsafeMutableBufferPointer { target in
                    var from = vImage_Buffer(data: source.baseAddress, height: 1, width: vImagePixelCount(values), rowBytes: values * 4)
                    var to = vImage_Buffer(data: target.baseAddress, height: 1, width: vImagePixelCount(values), rowBytes: values * 2)
                    _ = vImageConvert_PlanarFtoPlanar16F(&from, &to, vImage_Flags(kvImageNoFlags))
                }
            }
        case .uint8:
            throw TrigsbinError.badManifest("SH is stored as bytes")
        }
        return halves
    }
}

// MARK: - Player

/// A .trigsbin opened for playback: streams its clips through a segment cache and evaluates the
/// clip showing at a time into Points on the GPU.
final class TrigsTimelinePlayer: @unchecked Sendable
{
    let file: TrigsbinFile
    let cache: SplatSegmentCache<TrigsClipSegment>
    private let pipeline: MTLComputePipelineState
    private let flipYZ: Bool
    /// Center & Fit, after orientation.
    private let fit: PointsFit

    var duration: Double { file.duration }
    var frameRate: Double { file.frameRate }
    var frameCount: Int { file.frameCount }

    /// Opens `file` and compiles the evaluation kernel; loads no clip yet, but `centerAndFit` reads
    /// where the first one's Gaussians sit.
    init(file: TrigsbinFile, device: MTLDevice, orientation: SplatOrientation, maxSHDegree: Int, centerAndFit: Bool = false, budget: Int) throws
    {
        self.file = file
        // TRiGS scenes are reconstructed in COLMAP's frame, like 3DGS .ply.
        let flipYZ = orientation != .asStored
        self.flipYZ = flipYZ
        var fit = PointsFit.identity
        if centerAndFit
        {
            fit = PointsFit(positions: try TrigsClipSegment.means(file: file, index: 0), trimming: PointsFit.splatTrimming)
            if flipYZ { fit = fit.flippedYZ() }
        }
        self.fit = fit
        let library = try device.makeLibrary(source: Self.kernelSource, options: nil)
        guard let function = library.makeFunction(name: "trigsEvaluate") else { throw TrigsbinError.badManifest("kernel missing") }
        pipeline = try device.makeComputePipelineState(function: function)
        cache = SplatSegmentCache(budget: budget) { [fit] index in
            try TrigsClipSegment.load(file: file, index: index, device: device, flipYZ: flipYZ, maxSHDegree: maxSHDegree,
                                      fitScale: fit.scale)
        }
    }

    /// The clip showing at `time` seconds from the start.
    func clipIndex(at time: Double) -> Int
    {
        let frame = min(max(Int((time * file.frameRate).rounded(.down)), 0), file.frameCount - 1)
        return file.clipIndex(atFrame: frame)
    }

    struct Frame
    {
        let points: Satin.Points
        let segment: TrigsClipSegment
    }

    /// The splats at `time`, evaluated into new buffers on `commandBuffer`. While the clip
    /// showing then isn't in memory, `.asynchronous` returns nil and `.synchronous` waits for it.
    func clipFrame(at time: Double, policy: Node.ExecutionPolicy, commandBuffer: MTLCommandBuffer, allocator: GPUAllocator) throws -> Frame?
    {
        let index = clipIndex(at: time)
        guard let segment = try cache.segment(index, policy: policy) else { return nil }
        return try evaluate(segment, at: time, commandBuffer: commandBuffer, allocator: allocator)
    }

    private struct Uniforms
    {
        var count: UInt32
        var staticCount: UInt32
        var dynamicCount: UInt32
        var flipYZ: UInt32
        var time: Float
        var cullThreshold: Float
        var reserved0: Float = 0
        var reserved1: Float = 0
        var fit: SIMD4<Float>
    }

    func evaluate(_ segment: TrigsClipSegment, at time: Double, commandBuffer: MTLCommandBuffer, allocator: GPUAllocator) throws -> Frame
    {
        let count = segment.count
        let positions = try allocator.makeBuffer(length: max(count, 1) * 12, memoryClass: .gpuOnly, label: "TRiGS Positions")
        let rotations = try allocator.makeBuffer(length: max(count, 1) * 16, memoryClass: .gpuOnly, label: "TRiGS Frame Rotations")
        let colors = try allocator.makeBuffer(length: max(count, 1) * 16, memoryClass: .gpuOnly, label: "TRiGS Frame Colors")

        if count > 0
        {
            guard let encoder = commandBuffer.makeComputeCommandEncoder() else
            {
                throw FabricError(.execution(.gpu), severity: .recoverable, message: "Unable to encode TRiGS evaluation")
            }
            var uniforms = Uniforms(count: UInt32(count), staticCount: UInt32(segment.staticCount),
                                    dynamicCount: UInt32(segment.dynamicCount), flipYZ: flipYZ ? 1 : 0,
                                    time: Float(time - segment.timeOrigin), cullThreshold: file.temporalCullThreshold, fit: fit.packed)
            encoder.label = "TRiGS Evaluate"
            encoder.setComputePipelineState(pipeline)
            encoder.setBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
            encoder.setBuffer(segment.means, offset: 0, index: 1)
            encoder.setBuffer(segment.quats, offset: 0, index: 2)
            encoder.setBuffer(segment.baseColors, offset: 0, index: 3)
            encoder.setBuffer(segment.motion ?? segment.means, offset: 0, index: 4)
            encoder.setBuffer(positions, offset: 0, index: 5)
            encoder.setBuffer(rotations, offset: 0, index: 6)
            encoder.setBuffer(colors, offset: 0, index: 7)
            encoder.dispatchThreads(MTLSize(width: count, height: 1, depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: min(pipeline.maxTotalThreadsPerThreadgroup, 256), height: 1, depth: 1))
            encoder.endEncoding()
        }

        func published(_ buffer: MTLBuffer, components: Int, stride: Int) -> PublishedAttribute
        {
            PublishedAttribute(adopting: buffer, layout: AttributeLayout(scalar: .float32, components: components, byteOffset: 0, byteStride: stride),
                               count: count)
        }
        var attributes: [(AttributeName, PublishedAttribute)] = [
            (.position, published(positions, components: 3, stride: 12)),
            (.color, published(colors, components: 4, stride: 16)),
            (SplatPoints.scaleKey, segment.scales),
            (SplatPoints.rotationKey, published(rotations, components: 4, stride: 16)),
        ]
        if let sh = segment.sh { attributes.append((SplatPoints.shKey, sh)) }
        let points = try Satin.Points(attributes: attributes, bounds: nil)
        return Frame(points: points, segment: segment)
    }

    // MARK: Kernel

    /// TRiGS' `se3_bezier_v1` per Gaussian, as the trainer's `_deform` computes it: a twist from a
    /// base velocity plus a quadratic Bézier over the Gaussian's ±2σ window, its exponential map
    /// about the pivot, and a temporal opacity, renormalized above the cull threshold.
    static let kernelSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct TrigsUniforms {
        uint count;
        uint staticCount;
        uint dynamicCount;
        uint flipYZ;
        float time;
        float cullThreshold;
        float reserved0;
        float reserved1;
        float4 fit; // offset, then scale
    };

    inline float3 trigsBezier(float3 c0, float3 c1, float3 c2, float t) {
        const float u = 1.0 - t;
        return u * u * c0 + 2.0 * u * t * c1 + t * t * c2;
    }

    // Quaternions as float4(w, x, y, z).
    inline float4 trigsMultiply(float4 a, float4 b) {
        return float4(a.x * b.x - a.y * b.y - a.z * b.z - a.w * b.w,
                      a.x * b.y + a.y * b.x + a.z * b.w - a.w * b.z,
                      a.x * b.z - a.y * b.w + a.z * b.x + a.w * b.y,
                      a.x * b.w + a.y * b.z - a.z * b.y + a.w * b.x);
    }

    inline float3 trigsRotate(float4 q, float3 v) {
        const float3 u = q.yzw;
        return v + 2.0 * cross(u, cross(u, v) + q.x * v);
    }

    kernel void trigsEvaluate(constant TrigsUniforms &uniforms [[buffer(0)]],
                              device const packed_float3 *means [[buffer(1)]],
                              device const float4 *quats [[buffer(2)]],
                              device const float4 *baseColors [[buffer(3)]],
                              device const float *motion [[buffer(4)]],
                              device packed_float3 *positions [[buffer(5)]],
                              device float4 *rotations [[buffer(6)]],
                              device float4 *colors [[buffer(7)]],
                              uint id [[thread_position_in_grid]]) {
        if (id >= uniforms.count) { return; }
        float3 p = float3(means[id]);
        float4 q = quats[id];
        const float qLength = length(q);
        q = qLength > 1e-8 ? q / qLength : float4(1.0, 0.0, 0.0, 0.0);
        float4 color = baseColors[id];

        if (id >= uniforms.staticCount) {
            const uint i = id - uniforms.staticCount;
            const uint n = uniforms.dynamicCount;
            // Plane `plane` (in units of n floats) at row i, three components.
            #define TRIGS_V3(plane) float3(motion[(plane) * n + 3 * i], motion[(plane) * n + 3 * i + 1], motion[(plane) * n + 3 * i + 2])
            const float mu = motion[i];
            const float sigma = max(exp(motion[n + i]), 1e-6);
            const float3 anchor = TRIGS_V3(2);
            const float tau = clamp((uniforms.time - (mu - 2.0 * sigma)) / (4.0 * sigma), 0.0, 1.0);
            const float3 omega = TRIGS_V3(5) + trigsBezier(TRIGS_V3(11), TRIGS_V3(17), TRIGS_V3(23), tau);
            const float3 nu = TRIGS_V3(8) + trigsBezier(TRIGS_V3(14), TRIGS_V3(20), TRIGS_V3(26), tau);
            #undef TRIGS_V3

            // Split the twist about the pivot: the rotation's axis through the anchor, and the
            // velocity along it.
            float3 anchorPerp = anchor;
            float3 nuParallel = nu;
            const float omega2 = dot(omega, omega);
            if (omega2 >= 1e-8) {
                const float denominator = max(omega2, 1e-10);
                anchorPerp = anchor - (dot(anchor, omega) / denominator) * omega;
                nuParallel = (dot(nu, omega) / denominator) * omega;
            }

            const float dt = uniforms.time - mu;
            const float3 rho = clamp(nuParallel * dt, -1e4, 1e4);
            const float3 phi = clamp(omega * dt, -1e4, 1e4);
            const float theta2 = dot(phi, phi);
            float4 relative;
            float b;
            float c;
            if (theta2 < 1e-8) {
                relative = float4(1.0 - theta2 / 8.0, phi * (0.5 - theta2 / 48.0));
                b = 0.5 - theta2 / 24.0;
                c = 1.0 / 6.0 - theta2 / 120.0;
            } else {
                const float theta = sqrt(theta2);
                relative = float4(cos(0.5 * theta), phi * (sin(0.5 * theta) / theta));
                b = (1.0 - cos(theta)) / theta2;
                c = (theta - sin(theta)) / (theta2 * theta);
            }
            relative = normalize(relative);
            const float3 phiCrossRho = cross(phi, rho);
            const float3 translation = rho + b * phiCrossRho + c * cross(phi, phiCrossRho);

            p = trigsRotate(relative, p - anchorPerp) + anchorPerp + translation;
            q = trigsMultiply(relative, q);

            float gamma = exp(-0.5 * (dt / sigma) * (dt / sigma));
            if (uniforms.cullThreshold > 0.0) {
                gamma = max((gamma - uniforms.cullThreshold) / (1.0 - uniforms.cullThreshold), 0.0);
            }
            color.a *= gamma;

            if (!all(isfinite(p))) { p = float3(0.0); color.a = 0.0; }
            if (!all(isfinite(q)) || dot(q, q) < 1e-16) { q = float4(1.0, 0.0, 0.0, 0.0); }
        }

        // Out to the Points' x y z w, turned 180° about X when asked: w' = -x, x' = w, y' = -z, z' = y.
        float4 rotation;
        if (uniforms.flipYZ != 0) {
            p = float3(p.x, -p.y, -p.z);
            rotation = float4(q.x, -q.w, q.z, -q.y);
        } else {
            rotation = float4(q.y, q.z, q.w, q.x);
        }
        positions[id] = packed_float3(p * uniforms.fit.w + uniforms.fit.xyz);
        rotations[id] = rotation;
        colors[id] = color;
    }
    """
}
