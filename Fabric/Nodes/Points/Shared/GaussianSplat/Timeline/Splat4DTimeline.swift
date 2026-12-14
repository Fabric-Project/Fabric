//
//  Splat4DTimeline.swift
//  Fabric
//

import Foundation
internal import libzstd
import Metal
import Satin
import simd

/// A .splat4d file (splats4D, github.com/adamraudonis/splats4D): the same splats in every frame,
/// quantized, with the attributes that never change in one static section and the rest in closed
/// GOPs of key-frame bins plus per-frame deltas, each stream zstd-compressed byte planes.
///
/// Opening one reads the header and the static section; GOPs are read by offset when played, so a
/// file of any length streams GOP by GOP. A decoded frame is an antimatter15 .splat record per
/// splat: rotation w x y z centered on 128, color as displayed, opacity in alpha.
final class Splat4DFile: @unchecked Sendable
{
    struct Steps: Sendable
    {
        var pos: Float
        var basePos: Float
        var scaleLog: Float
        var baseScaleLog: Float
        var rgb: Int32
        var alpha: Int32
        var rot: Int32
    }

    struct GOP: Sendable
    {
        let offset: Int
        let length: Int
        /// Frames, inclusive.
        let firstFrame: Int
        let lastFrame: Int
    }

    /// Attribute ids, as GOP streams name them, and their channels.
    static let channels = [3, 4, 3, 1, 3] // pos, rot, rgb, alpha, scale

    let url: URL
    let count: Int
    let frameCount: Int
    let frameRate: Double
    let steps: Steps
    let gops: [GOP]
    /// Dynamic splats per attribute.
    let dynamicCounts: [Int]

    // The static section, decoded once.
    /// Per attribute (a * count + splat): the splat's slot among the attribute's dynamic splats, or -1.
    let slots: [Int32]
    let basePositions: [Int32]
    let baseLogScales: [Int32]
    let baseColors: [UInt8]
    let baseAlphas: [UInt8]
    /// w x y z, stored + 128.
    let baseRotations: [UInt8]

    var duration: Double { Double(frameCount) / frameRate }

    init(url: URL) throws
    {
        self.url = url
        let reader = try FileReader(url: url)

        let prefix = try reader.read(offset: 0, length: 12)
        guard prefix.count == 12, prefix.prefix(4) == Data("SP4D".utf8) else { throw Splat4DError.notSplat4D }
        let version = prefix.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt16.self).littleEndian }
        guard version == 1 else { throw Splat4DError.unsupported("version \(version)") }
        let jsonLength = Int(prefix.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 8, as: UInt32.self).littleEndian })
        guard let header = try JSONSerialization.jsonObject(with: try reader.read(offset: 12, length: jsonLength)) as? [String: Any] else
        {
            throw Splat4DError.badHeader("the header can't be read")
        }

        func number(_ dictionary: [String: Any]?, _ key: String) throws -> NSNumber
        {
            guard let value = dictionary?[key] as? NSNumber else { throw Splat4DError.badHeader("no \(key)") }
            return value
        }
        count = try number(header, "n").intValue
        frameCount = try number(header, "t").intValue
        frameRate = try number(header, "fps").doubleValue
        guard count > 0, frameCount > 0, frameRate > 0 else { throw Splat4DError.badHeader("an empty scene") }

        let steps = header["steps"] as? [String: Any]
        self.steps = Steps(pos: try number(steps, "pos").floatValue,
                           basePos: try number(steps, "base_pos").floatValue,
                           scaleLog: try number(steps, "scale_log").floatValue,
                           baseScaleLog: try number(steps, "base_scale_log").floatValue,
                           rgb: try number(steps, "rgb").int32Value,
                           alpha: try number(steps, "alpha").int32Value,
                           rot: try number(steps, "rot").int32Value)

        gops = try (header["gops"] as? [[String: Any]] ?? []).map {
            GOP(offset: try number($0, "offset").intValue, length: try number($0, "len").intValue,
                firstFrame: try number($0, "f0").intValue, lastFrame: try number($0, "f1").intValue)
        }
        guard !gops.isEmpty else { throw Splat4DError.badHeader("no GOPs") }

        // The static section: five masks (pos, rot, rgb, alpha, scale; 1 = static), then the bases.
        let section = header["static_section"] as? [String: Any]
        let data = try reader.read(offset: try number(section, "offset").intValue, length: try number(section, "len").intValue)
        var streams = Splat4DStreams(data: data)
        let n = count

        var slots = [Int32](repeating: -1, count: n * 5)
        var dynamicCounts = [Int](repeating: 0, count: 5)
        for attribute in 0 ..< 5
        {
            let bits = try streams.next().symbols()
            guard bits.count >= (n + 7) / 8 else { throw Splat4DError.badHeader("a short mask") }
            var dynamic: Int32 = 0
            for i in 0 ..< n where UInt8(truncatingIfNeeded: bits[i / 8]) & (128 >> UInt8(i % 8)) == 0
            {
                slots[attribute * n + i] = dynamic
                dynamic += 1
            }
            dynamicCounts[attribute] = Int(dynamic)
        }
        self.slots = slots
        self.dynamicCounts = dynamicCounts

        /// Spatial deltas along the splat order, zigzagged, per channel.
        func undelta(_ symbols: [UInt32], channels: Int) throws -> [Int32]
        {
            guard symbols.count == n * channels else { throw Splat4DError.badHeader("a base of \(symbols.count) values") }
            var result = [Int32](repeating: 0, count: symbols.count)
            var previous = [Int32](repeating: 0, count: channels)
            for i in 0 ..< n
            {
                for c in 0 ..< channels
                {
                    previous[c] &+= Splat4DStreams.unzigzag(symbols[i * channels + c])
                    result[i * channels + c] = previous[c]
                }
            }
            return result
        }
        func bytes(_ symbols: [UInt32], channels: Int) throws -> [UInt8]
        {
            guard symbols.count == n * channels else { throw Splat4DError.badHeader("a base of \(symbols.count) values") }
            return symbols.map { UInt8(truncatingIfNeeded: $0) }
        }
        basePositions = try undelta(try streams.next().symbols(), channels: 3)
        baseLogScales = try undelta(try streams.next().symbols(), channels: 3)
        baseColors = try bytes(try streams.next().symbols(), channels: 3)
        baseAlphas = try bytes(try streams.next().symbols(), channels: 1)
        baseRotations = try bytes(try streams.next().symbols(), channels: 4)
    }

    /// The GOP holding frame `frame`.
    func gopIndex(atFrame frame: Int) -> Int
    {
        gops.firstIndex { $0.firstFrame <= frame && frame <= $0.lastFrame } ?? (frame < gops[0].firstFrame ? 0 : gops.count - 1)
    }
}

/// One GOP in GPU memory: each dynamic attribute's key-frame bins and per-frame deltas, as stored
/// (zigzagged symbols at their own width), for the GPU to rebuild any frame of it.
final class Splat4DSegment: SplatSegment, @unchecked Sendable
{
    let gop: Splat4DFile.GOP
    /// Per attribute: key and delta symbols, nil when no splat has the attribute dynamic.
    let keys: [MTLBuffer?]
    let deltas: [MTLBuffer?]
    let keyWidths: [UInt32]
    let deltaWidths: [UInt32]
    let byteSize: Int

    init(gop: Splat4DFile.GOP, keys: [MTLBuffer?], deltas: [MTLBuffer?], keyWidths: [UInt32], deltaWidths: [UInt32])
    {
        self.gop = gop
        self.keys = keys
        self.deltas = deltas
        self.keyWidths = keyWidths
        self.deltaWidths = deltaWidths
        byteSize = (keys + deltas).reduce(0) { $0 + ($1?.length ?? 0) }
    }

    /// Where every splat sits in this GOP's key frame, as stored: what the kernel works out for frame 0.
    func keyFramePositions(of file: Splat4DFile) -> [Float]
    {
        var positions = file.basePositions.map { Float($0) * file.steps.basePos }
        guard let keys = keys[0] else { return positions }
        let symbols = keys.contents()
        let width = Int(keyWidths[0])
        for i in 0 ..< file.count where file.slots[i] >= 0
        {
            for c in 0 ..< 3
            {
                let offset = (Int(file.slots[i]) * 3 + c) * width
                var symbol: UInt32 = 0
                for byte in 0 ..< width { symbol |= UInt32(symbols.load(fromByteOffset: offset + byte, as: UInt8.self)) << (8 * byte) }
                positions[i * 3 + c] = Float(Splat4DStreams.unzigzag(symbol)) * file.steps.pos
            }
        }
        return positions
    }

    static func load(file: Splat4DFile, index: Int, device: MTLDevice) throws -> Splat4DSegment
    {
        let gop = file.gops[index]
        let data = try FileReader(url: file.url).read(offset: gop.offset, length: gop.length)
        guard data.count == gop.length, data.count >= 2 else { throw Splat4DError.badHeader("GOP \(index) is cut short") }
        let streamCount = Int(data.withUnsafeBytes { $0.loadUnaligned(as: UInt16.self).littleEndian })
        let frames = gop.lastFrame - gop.firstFrame + 1

        // A table of contents, then the payloads in its order.
        var entries: [(attribute: Int, kind: UInt8, width: Int, elements: Int, length: Int)] = []
        var offset = 2
        for _ in 0 ..< streamCount
        {
            guard offset + 11 <= data.count else { throw Splat4DError.badHeader("GOP \(index)'s table is cut short") }
            let entry = data.withUnsafeBytes { raw in
                (attribute: Int(raw[offset]), kind: raw[offset + 1], width: Int(raw[offset + 2]),
                 elements: Int(raw.loadUnaligned(fromByteOffset: offset + 3, as: UInt32.self).littleEndian),
                 length: Int(raw.loadUnaligned(fromByteOffset: offset + 7, as: UInt32.self).littleEndian))
            }
            entries.append(entry)
            offset += 11
        }

        var keys = [MTLBuffer?](repeating: nil, count: 5)
        var deltas = [MTLBuffer?](repeating: nil, count: 5)
        var keyWidths = [UInt32](repeating: 1, count: 5)
        var deltaWidths = [UInt32](repeating: 1, count: 5)
        for entry in entries
        {
            try Task.checkCancellation()
            guard entry.attribute < 5, [1, 2, 4].contains(entry.width), offset + entry.length <= data.count else
            {
                throw Splat4DError.badHeader("GOP \(index) has a bad stream")
            }
            let values = file.dynamicCounts[entry.attribute] * Splat4DFile.channels[entry.attribute]
            let expected = entry.kind == 0 ? values : (frames - 1) * values
            guard entry.elements == expected else { throw Splat4DError.badHeader("GOP \(index) has \(entry.elements) values, not \(expected)") }

            let planes = try Splat4DStreams.decompress(data, offset: offset, length: entry.length, rawLength: entry.elements * entry.width)
            offset += entry.length
            guard let buffer = device.makeBuffer(length: max(entry.elements * entry.width, 16), options: .storageModeShared) else
            {
                throw SplatPublishError.outOfMemory("splat4d GOP")
            }
            buffer.label = "splat4d GOP \(index)"
            Splat4DStreams.unshuffle(planes, width: entry.width, elements: entry.elements, into: buffer.contents())
            if entry.kind == 0
            {
                keys[entry.attribute] = buffer
                keyWidths[entry.attribute] = UInt32(entry.width)
            }
            else if entry.kind == 1
            {
                deltas[entry.attribute] = buffer
                deltaWidths[entry.attribute] = UInt32(entry.width)
            }
        }
        for attribute in 0 ..< 5 where file.dynamicCounts[attribute] > 0 && keys[attribute] == nil
        {
            throw Splat4DError.badHeader("GOP \(index) has no key frame for attribute \(attribute)")
        }
        return Splat4DSegment(gop: gop, keys: keys, deltas: deltas, keyWidths: keyWidths, deltaWidths: deltaWidths)
    }
}

/// A .splat4d opened for playback: the static section on the GPU, GOPs streamed through a cache,
/// and the frame showing rebuilt from the GOP's key frame and deltas on the GPU.
final class Splat4DTimelinePlayer: SplatTimelinePlayer, @unchecked Sendable
{
    let file: Splat4DFile
    let cache: SplatSegmentCache<Splat4DSegment>
    private let pipeline: MTLComputePipelineState
    private let flipYZ: Bool
    /// Center & Fit, after orientation.
    private let fit: PointsFit
    private let slots: MTLBuffer
    private let basePositions: MTLBuffer
    private let baseLogScales: MTLBuffer
    private let baseColors: MTLBuffer
    private let baseAlphas: MTLBuffer
    private let baseRotations: MTLBuffer
    /// Stands in for an attribute no splat has dynamic.
    private let placeholder: MTLBuffer

    var duration: Double { file.duration }
    var frameRate: Double { file.frameRate }
    var frameCount: Int { file.frameCount }
    var segmentCount: Int { file.gops.count }

    init(file: Splat4DFile, device: MTLDevice, orientation: SplatOrientation, centerAndFit: Bool = false, budget: Int) throws
    {
        self.file = file
        // splats4D converts COLMAP-frame .splat files.
        flipYZ = orientation != .asStored
        if centerAndFit
        {
            let first = try Splat4DSegment.load(file: file, index: 0, device: device)
            let fit = PointsFit(positions: first.keyFramePositions(of: file), trimming: PointsFit.splatTrimming)
            self.fit = flipYZ ? fit.flippedYZ() : fit
        }
        else
        {
            fit = .identity
        }
        let library = try device.makeLibrary(source: Self.kernelSource, options: nil)
        guard let function = library.makeFunction(name: "splat4dFrame") else { throw Splat4DError.unsupported("kernel missing") }
        pipeline = try device.makeComputePipelineState(function: function)

        func buffer<T>(_ values: [T], _ label: String) throws -> MTLBuffer
        {
            let made = values.withUnsafeBytes { raw in
                raw.count > 0 ? device.makeBuffer(bytes: raw.baseAddress!, length: raw.count, options: .storageModeShared)
                              : device.makeBuffer(length: 16, options: .storageModeShared)
            }
            guard let made else { throw SplatPublishError.outOfMemory(label) }
            made.label = label
            return made
        }
        slots = try buffer(file.slots, "splat4d Slots")
        basePositions = try buffer(file.basePositions, "splat4d Positions")
        baseLogScales = try buffer(file.baseLogScales, "splat4d Scales")
        baseColors = try buffer(file.baseColors, "splat4d Colors")
        baseAlphas = try buffer(file.baseAlphas, "splat4d Alphas")
        baseRotations = try buffer(file.baseRotations, "splat4d Rotations")
        placeholder = try buffer([UInt32](repeating: 0, count: 4), "splat4d Placeholder")
        cache = SplatSegmentCache(budget: budget) { index in try Splat4DSegment.load(file: file, index: index, device: device) }
    }

    func segmentIndex(at time: Double) -> Int { file.gopIndex(atFrame: frameIndex(at: time)) }
    func prefetch(_ index: Int) { cache.prefetch(index) }
    func setBudget(_ bytes: Int) { cache.setBudget(bytes) }

    private struct Uniforms
    {
        var count: UInt32
        var localFrame: UInt32
        var flipYZ: UInt32
        var reserved: UInt32 = 0
        var stepPos: Float
        var stepBasePos: Float
        var stepScaleLog: Float
        var stepBaseScaleLog: Float
        var stepRGB: Int32
        var stepAlpha: Int32
        var stepRot: Int32
        var reserved1: Int32 = 0
        var fit: SIMD4<Float>
    }

    func frame(at time: Double, policy: Node.ExecutionPolicy, commandBuffer: MTLCommandBuffer, allocator: GPUAllocator) throws -> SplatTimelineFrame?
    {
        let frameIndex = frameIndex(at: time)
        let index = file.gopIndex(atFrame: frameIndex)
        guard let segment = try cache.segment(index, policy: policy) else { return nil }
        return try rebuild(segment, frame: frameIndex, commandBuffer: commandBuffer, allocator: allocator)
    }

    func rebuild(_ segment: Splat4DSegment, frame: Int, commandBuffer: MTLCommandBuffer, allocator: GPUAllocator) throws -> SplatTimelineFrame
    {
        let count = file.count
        let positions = try allocator.makeBuffer(length: count * 12, memoryClass: .gpuOnly, label: "splat4d Frame Positions")
        let scales = try allocator.makeBuffer(length: count * 12, memoryClass: .gpuOnly, label: "splat4d Frame Scales")
        let colors = try allocator.makeBuffer(length: count * 16, memoryClass: .gpuOnly, label: "splat4d Frame Colors")
        let rotations = try allocator.makeBuffer(length: count * 16, memoryClass: .gpuOnly, label: "splat4d Frame Rotations")

        guard let encoder = commandBuffer.makeComputeCommandEncoder() else
        {
            throw FabricError(.execution(.gpu), severity: .recoverable, message: "Unable to encode splat4d frame")
        }
        let steps = file.steps
        let local = min(max(frame - segment.gop.firstFrame, 0), segment.gop.lastFrame - segment.gop.firstFrame)
        var uniforms = Uniforms(count: UInt32(count), localFrame: UInt32(local), flipYZ: flipYZ ? 1 : 0,
                                stepPos: steps.pos, stepBasePos: steps.basePos, stepScaleLog: steps.scaleLog,
                                stepBaseScaleLog: steps.baseScaleLog, stepRGB: steps.rgb, stepAlpha: steps.alpha, stepRot: steps.rot, fit: fit.packed)
        // Dynamic counts, then key widths, then delta widths.
        var meta = file.dynamicCounts.map { UInt32($0) } + segment.keyWidths + segment.deltaWidths
        encoder.label = "splat4d Frame"
        encoder.setComputePipelineState(pipeline)
        encoder.setBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
        encoder.setBytes(&meta, length: meta.count * 4, index: 1)
        encoder.setBuffer(slots, offset: 0, index: 2)
        encoder.setBuffer(basePositions, offset: 0, index: 3)
        encoder.setBuffer(baseLogScales, offset: 0, index: 4)
        encoder.setBuffer(baseColors, offset: 0, index: 5)
        encoder.setBuffer(baseAlphas, offset: 0, index: 6)
        encoder.setBuffer(baseRotations, offset: 0, index: 7)
        for attribute in 0 ..< 5
        {
            encoder.setBuffer(segment.keys[attribute] ?? placeholder, offset: 0, index: 8 + attribute)
            encoder.setBuffer(segment.deltas[attribute] ?? placeholder, offset: 0, index: 13 + attribute)
        }
        encoder.setBuffer(positions, offset: 0, index: 18)
        encoder.setBuffer(scales, offset: 0, index: 19)
        encoder.setBuffer(colors, offset: 0, index: 20)
        encoder.setBuffer(rotations, offset: 0, index: 21)
        encoder.dispatchThreads(MTLSize(width: count, height: 1, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: min(pipeline.maxTotalThreadsPerThreadgroup, 256), height: 1, depth: 1))
        encoder.endEncoding()

        func published(_ buffer: MTLBuffer, components: Int, stride: Int) -> PublishedAttribute
        {
            PublishedAttribute(adopting: buffer, layout: AttributeLayout(scalar: .float32, components: components, byteOffset: 0, byteStride: stride),
                               count: count)
        }
        let points = try Satin.Points(attributes: [
            (.position, published(positions, components: 3, stride: 12)),
            (.color, published(colors, components: 4, stride: 16)),
            (SplatPoints.scaleKey, published(scales, components: 3, stride: 12)),
            (SplatPoints.rotationKey, published(rotations, components: 4, stride: 16)),
        ], bounds: nil)
        return SplatTimelineFrame(points: points, count: count, segment: segment)
    }

    // MARK: Kernel

    /// One splat per thread: each attribute from the static section, or, when dynamic, its key-frame
    /// bin plus the GOP's deltas up to the frame, dequantized as the reference decoder does.
    static let kernelSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct Splat4DUniforms {
        uint count;
        uint localFrame;
        uint flipYZ;
        uint reserved;
        float stepPos;
        float stepBasePos;
        float stepScaleLog;
        float stepBaseScaleLog;
        int stepRGB;
        int stepAlpha;
        int stepRot;
        int reserved1;
        float4 fit; // offset, then scale
    };

    inline uint splat4dSymbol(device const uchar *symbols, uint width, uint index) {
        if (width == 1) { return symbols[index]; }
        if (width == 2) { return ((device const ushort *)symbols)[index]; }
        return ((device const uint *)symbols)[index];
    }

    inline int splat4dUnzigzag(uint z) {
        return int(z >> 1) ^ -int(z & 1u);
    }

    /// The bin of channel `channel` of dynamic slot `slot` at the uniforms' frame.
    inline int splat4dBin(device const uchar *keys, device const uchar *deltas, uint keyWidth, uint deltaWidth,
                          uint slot, uint channels, uint channel, uint dynamicCount, uint localFrame) {
        const uint value = slot * channels + channel;
        int bin = splat4dUnzigzag(splat4dSymbol(keys, keyWidth, value));
        const uint perFrame = dynamicCount * channels;
        for (uint f = 1; f <= localFrame; ++f) {
            bin += splat4dUnzigzag(splat4dSymbol(deltas, deltaWidth, (f - 1) * perFrame + value));
        }
        return bin;
    }

    kernel void splat4dFrame(constant Splat4DUniforms &u [[buffer(0)]],
                             constant uint *meta [[buffer(1)]],
                             device const int *slots [[buffer(2)]],
                             device const int *basePositions [[buffer(3)]],
                             device const int *baseLogScales [[buffer(4)]],
                             device const uchar *baseColors [[buffer(5)]],
                             device const uchar *baseAlphas [[buffer(6)]],
                             device const uchar *baseRotations [[buffer(7)]],
                             device const uchar *posKeys [[buffer(8)]],
                             device const uchar *rotKeys [[buffer(9)]],
                             device const uchar *rgbKeys [[buffer(10)]],
                             device const uchar *alphaKeys [[buffer(11)]],
                             device const uchar *scaleKeys [[buffer(12)]],
                             device const uchar *posDeltas [[buffer(13)]],
                             device const uchar *rotDeltas [[buffer(14)]],
                             device const uchar *rgbDeltas [[buffer(15)]],
                             device const uchar *alphaDeltas [[buffer(16)]],
                             device const uchar *scaleDeltas [[buffer(17)]],
                             device packed_float3 *positions [[buffer(18)]],
                             device packed_float3 *scales [[buffer(19)]],
                             device float4 *colors [[buffer(20)]],
                             device float4 *rotations [[buffer(21)]],
                             uint i [[thread_position_in_grid]]) {
        if (i >= u.count) { return; }
        const uint n = u.count;
        // meta: dynamic counts [0, 5), key widths [5, 10), delta widths [10, 15).

        float3 p;
        const int posSlot = slots[0 * n + i];
        for (uint c = 0; c < 3; ++c) {
            p[c] = posSlot >= 0
                ? float(splat4dBin(posKeys, posDeltas, meta[5], meta[10], uint(posSlot), 3, c, meta[0], u.localFrame)) * u.stepPos
                : float(basePositions[i * 3 + c]) * u.stepBasePos;
        }

        float4 q; // w x y z, as stored centered on 0
        const int rotSlot = slots[1 * n + i];
        for (uint c = 0; c < 4; ++c) {
            q[c] = rotSlot >= 0
                ? float(clamp(splat4dBin(rotKeys, rotDeltas, meta[6], meta[11], uint(rotSlot), 4, c, meta[1], u.localFrame) * u.stepRot, -128, 127))
                : float(int(baseRotations[i * 4 + c]) - 128);
        }
        const float qLength = length(q);
        q = qLength > 0.0 ? q / qLength : float4(1.0, 0.0, 0.0, 0.0);

        float4 color;
        const int rgbSlot = slots[2 * n + i];
        for (uint c = 0; c < 3; ++c) {
            color[c] = rgbSlot >= 0
                ? float(clamp(splat4dBin(rgbKeys, rgbDeltas, meta[7], meta[12], uint(rgbSlot), 3, c, meta[2], u.localFrame) * u.stepRGB, 0, 255)) / 255.0
                : float(baseColors[i * 3 + c]) / 255.0;
        }
        const int alphaSlot = slots[3 * n + i];
        color.a = alphaSlot >= 0
            ? float(clamp(splat4dBin(alphaKeys, alphaDeltas, meta[8], meta[13], uint(alphaSlot), 1, 0, meta[3], u.localFrame) * u.stepAlpha, 0, 255)) / 255.0
            : float(baseAlphas[i]) / 255.0;

        float3 s;
        const int scaleSlot = slots[4 * n + i];
        for (uint c = 0; c < 3; ++c) {
            s[c] = exp(scaleSlot >= 0
                ? float(splat4dBin(scaleKeys, scaleDeltas, meta[9], meta[14], uint(scaleSlot), 3, c, meta[4], u.localFrame)) * u.stepScaleLog
                : float(baseLogScales[i * 3 + c]) * u.stepBaseScaleLog);
        }

        // Out to the Points' x y z w, turned 180° about X when asked: w' = -x, x' = w, y' = -z, z' = y.
        float4 rotation;
        if (u.flipYZ != 0) {
            p = float3(p.x, -p.y, -p.z);
            rotation = float4(q.x, -q.w, q.z, -q.y);
        } else {
            rotation = float4(q.y, q.z, q.w, q.x);
        }
        positions[i] = packed_float3(p * u.fit.w + u.fit.xyz);
        scales[i] = packed_float3(s * u.fit.w);
        colors[i] = color;
        rotations[i] = rotation;
    }
    """
}

// MARK: - Streams

/// A run of .splat4d streams: each a u8 attribute, u8 kind, u8 symbol width, u32 symbol count and
/// u32 compressed length, then that many bytes of zstd-compressed byte planes.
struct Splat4DStreams
{
    let data: Data
    var offset = 0

    struct Stream
    {
        let width: Int
        let elements: Int
        let planes: [UInt8]

        /// The symbols, each its little-endian bytes gathered from the planes.
        func symbols() -> [UInt32]
        {
            var result = [UInt32](repeating: 0, count: elements)
            for plane in 0 ..< width
            {
                for i in 0 ..< elements { result[i] |= UInt32(planes[plane * elements + i]) << (8 * plane) }
            }
            return result
        }
    }

    init(data: Data) { self.data = data }

    mutating func next() throws -> Stream
    {
        guard offset + 11 <= data.count else { throw Splat4DError.badHeader("the static section is cut short") }
        let (width, elements, length) = data.withUnsafeBytes { raw in
            (Int(raw[offset + 2]),
             Int(raw.loadUnaligned(fromByteOffset: offset + 3, as: UInt32.self).littleEndian),
             Int(raw.loadUnaligned(fromByteOffset: offset + 7, as: UInt32.self).littleEndian))
        }
        offset += 11
        guard [1, 2, 4].contains(width), offset + length <= data.count else { throw Splat4DError.badHeader("a bad static stream") }
        let planes = try Self.decompress(data, offset: offset, length: length, rawLength: elements * width)
        offset += length
        return Stream(width: width, elements: elements, planes: planes)
    }

    static func decompress(_ data: Data, offset: Int, length: Int, rawLength: Int) throws -> [UInt8]
    {
        var output = [UInt8](repeating: 0, count: rawLength)
        guard rawLength > 0 else { return output }
        let result = data.withUnsafeBytes { source in
            output.withUnsafeMutableBytes { target in
                ZSTD_decompress(target.baseAddress, rawLength, source.baseAddress! + offset, length)
            }
        }
        guard ZSTD_isError(result) == 0, result == rawLength else
        {
            throw Splat4DError.badHeader("a stream doesn't decompress")
        }
        return output
    }

    /// Byte planes back to `width`-byte little-endian symbols at `destination`.
    static func unshuffle(_ planes: [UInt8], width: Int, elements: Int, into destination: UnsafeMutableRawPointer)
    {
        let bytes = destination.assumingMemoryBound(to: UInt8.self)
        planes.withUnsafeBufferPointer { source in
            for plane in 0 ..< width
            {
                let from = source.baseAddress! + plane * elements
                for i in 0 ..< elements { bytes[i * width + plane] = from[i] }
            }
        }
    }

    static func unzigzag(_ z: UInt32) -> Int32
    {
        Int32(bitPattern: z >> 1) ^ -Int32(bitPattern: z & 1)
    }
}

/// Reads byte ranges of a file.
private struct FileReader
{
    let handle: FileHandle

    init(url: URL) throws
    {
        handle = try FileHandle(forReadingFrom: url)
    }

    func read(offset: Int, length: Int) throws -> Data
    {
        try handle.seek(toOffset: UInt64(offset))
        let data = try handle.read(upToCount: length) ?? Data()
        guard data.count == length else { throw Splat4DError.badHeader("the file ends early") }
        return data
    }
}

enum Splat4DError: Error, CustomStringConvertible
{
    case notSplat4D
    case unsupported(String)
    case badHeader(String)

    var description: String
    {
        switch self
        {
        case .notSplat4D: return "Not a .splat4d file"
        case .unsupported(let what): return "Unsupported .splat4d: \(what)"
        case .badHeader(let reason): return "The .splat4d is unusable: \(reason)"
        }
    }
}
