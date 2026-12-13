//
//  TrigsbinFile.swift
//  Fabric
//

import Foundation

/// A TRiGS runtime file (.trigsbin, from Open4DGS): a 64-byte header, a JSON manifest, then raw
/// little-endian tensors, each at its own offset. Opening one reads only the header and manifest;
/// tensors are read by offset when a clip is loaded, so a file of any length streams clip by clip.
///
/// Each clip holds the Gaussians visible during its time range, as a time-continuous motion model
/// (`trigs.se3_bezier_v1`) evaluated at any time. Gaussians that never move may sit in one static
/// group every clip shares, or in each clip.
///
/// Quaternions are stored w, x, y, z, as the TRiGS trainer writes them, though manifests label
/// them "xyzw": the w component is the large one in trained files.
final class TrigsbinFile: Sendable
{
    enum DType: String, Sendable
    {
        case float32, float16, uint8

        var byteSize: Int { self == .float32 ? 4 : self == .float16 ? 2 : 1 }
    }

    /// A tensor: `length` bytes at absolute `offset` in the file, exactly what its shape holds.
    /// Opening the file checks that it lies inside the file and holds its shape, so its numbers are
    /// safe to read and allocate by.
    struct Tensor: Sendable
    {
        let offset: Int
        let length: Int
        let dtype: DType
        let shape: [Int]

        var rows: Int { shape.first ?? 0 }
        /// Values per row: the product of the shape after the first dimension.
        var valuesPerRow: Int { shape.dropFirst().reduce(1, *) }
    }

    struct Clip: Sendable
    {
        let id: String
        /// Global frames this clip shows at full opacity, end exclusive.
        let coreFrames: Range<Int>
        /// Global frames this clip is active over, transitions included, end exclusive.
        let activeFrames: Range<Int>
        /// Seconds from the timeline's start to this clip's time zero: its Gaussians' center times
        /// are measured from here.
        let timeOrigin: Double
        let dynamicCount: Int
        let staticCount: Int
        /// SH coefficients per channel after the DC term.
        let shCoefficients: Int
        let dynamic: [String: Tensor]
        /// This clip's own static tensors, or the shared group's.
        let staticTensors: [String: Tensor]

        var count: Int { staticCount + dynamicCount }
    }

    let url: URL
    let frameRate: Double
    let frameCount: Int
    let clips: [Clip]
    /// Temporal opacities below this fade to nothing, renormalized above it; 0 for a plain Gaussian.
    let temporalCullThreshold: Float

    var duration: Double { Double(frameCount) / frameRate }

    /// The tensors a clip needs to be drawn.
    static let staticKeys = ["means", "scales", "quats", "opacities", "sh0", "shN"]
    static let motionKeys = ["times", "log_durations", "anchors",
                             "zeta_base_r", "zeta_base_t", "zeta_c0_r", "zeta_c0_t",
                             "zeta_c1_r", "zeta_c1_t", "zeta_c2_r", "zeta_c2_t"]

    private static let magic = Array("TRIGSBIN".utf8)
    private static let headerBytes = 64

    init(url: URL) throws
    {
        self.url = url
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        guard let header = try handle.read(upToCount: Self.headerBytes), header.count == Self.headerBytes,
              Array(header.prefix(8)) == Self.magic
        else { throw TrigsbinError.notTrigsbin }
        guard let fileSize = Int(exactly: try handle.seekToEnd()) else { throw TrigsbinError.badManifest("the file is too large") }

        // Every offset and length the file gives is checked against its size before it's used, so a
        // damaged file throws rather than trapping on a conversion or overflow.
        func u64(_ offset: Int, _ name: String) throws -> Int
        {
            let value = header.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: offset, as: UInt64.self).littleEndian }
            guard let int = Int(exactly: value), int <= fileSize else { throw TrigsbinError.badManifest("the \(name) is past the end of the file") }
            return int
        }
        // magic, u32 version, u32 header bytes, then u64: manifest offset, manifest length, payload offset.
        let manifestOffset = try u64(16, "manifest offset")
        let manifestLength = try u64(24, "manifest length")
        let payloadOffset = try u64(32, "payload offset")
        guard manifestLength <= fileSize - manifestOffset else { throw TrigsbinError.badManifest("the manifest runs past the end of the file") }

        try handle.seek(toOffset: UInt64(manifestOffset))
        guard let manifestData = try handle.read(upToCount: manifestLength), manifestData.count == manifestLength,
              let manifest = try JSONSerialization.jsonObject(with: manifestData) as? [String: Any]
        else { throw TrigsbinError.badManifest("the manifest can't be read") }

        let timeline = manifest["timeline"] as? [String: Any] ?? [:]
        guard let frameRate = (timeline["frameRate"] as? NSNumber)?.doubleValue, frameRate > 0 else
        {
            throw TrigsbinError.badManifest("no frame rate")
        }
        self.frameRate = frameRate

        let semantics = manifest["semantics"] as? [String: Any] ?? [:]
        let mode = semantics["temporalOpacityMode"] as? String ?? ""
        let threshold = (semantics["temporalCullThreshold"] as? NSNumber)?.floatValue ?? 0
        self.temporalCullThreshold = mode.contains("renormalized") ? max(0, min(threshold, 0.999)) : 0
        if let motionModel = semantics["dynamicMotionModel"] as? String, motionModel != "trigs.se3_bezier_v1"
        {
            throw TrigsbinError.badManifest("unsupported motion model \(motionModel)")
        }

        func tensors(_ group: Any?) throws -> [String: Tensor]
        {
            guard let group = group as? [String: Any] else { return [:] }
            var result: [String: Tensor] = [:]
            for (name, value) in group
            {
                guard let spec = value as? [String: Any],
                      let byteOffset = (spec["byteOffset"] as? NSNumber)?.intValue,
                      let length = (spec["byteLength"] as? NSNumber)?.intValue,
                      let dtype = DType(rawValue: spec["dtype"] as? String ?? ""),
                      let shape = spec["shape"] as? [NSNumber]
                else { continue }
                let dimensions = shape.map(\.intValue)

                // Inside the payload, inside the file, and long enough for its shape.
                guard byteOffset >= 0, length >= 0, dimensions.allSatisfy({ $0 >= 0 }),
                      byteOffset <= fileSize - payloadOffset, length <= fileSize - payloadOffset - byteOffset
                else { throw TrigsbinError.badManifest("\(name) lies outside the file") }
                // Its values, and its values per row, which a shape with no rows doesn't bound, mustn't
                // overflow: `rows`, `valuesPerRow` and their product are read without checks.
                func product(_ dimensions: ArraySlice<Int>) -> Int?
                {
                    var result = 1
                    for dimension in dimensions
                    {
                        let (next, overflow) = result.multipliedReportingOverflow(by: dimension)
                        guard !overflow else { return nil }
                        result = next
                    }
                    return result
                }
                guard let values = product(dimensions[...]), product(dimensions.dropFirst()) != nil,
                      values <= length / dtype.byteSize
                else { throw TrigsbinError.badManifest("\(name)'s shape \(dimensions) is larger than its \(length) bytes") }

                // The bytes its shape holds, not the length given: readers copy `length` bytes into
                // storage sized by the shape, so any bytes past it would overrun that storage.
                result[name] = Tensor(offset: payloadOffset + byteOffset, length: values * dtype.byteSize, dtype: dtype, shape: dimensions)
            }
            return result
        }

        /// A group's count must be its rows, so loading allocates only what the file holds.
        func checkedCount(_ count: Int, _ tensors: [String: Tensor], _ group: String) throws -> Int
        {
            guard count >= 0, count == 0 || tensors["means"]?.rows == count else
            {
                throw TrigsbinError.badManifest("\(group) says it has \(count) Gaussians, but its means don't match")
            }
            return count
        }

        let sharedStatic = manifest["static"] as? [String: Any]
        let sharedStaticTensors = try tensors(sharedStatic?["tensors"])
        let sharedStaticCount = try checkedCount((sharedStatic?["count"] as? NSNumber)?.intValue ?? 0, sharedStaticTensors, "the static group")

        var clips: [Clip] = []
        for case let clip as [String: Any] in manifest["clips"] as? [Any] ?? []
        {
            let global = clip["global"] as? [String: Any] ?? [:]
            let training = clip["training"] as? [String: Any] ?? [:]
            func frame(_ dictionary: [String: Any], _ key: String) -> Int? { (dictionary[key] as? NSNumber)?.intValue }
            guard let coreStart = frame(global, "coreFrameStart"), let coreEnd = frame(global, "coreFrameEndExclusive") else { continue }
            let activeStart = frame(global, "activeFrameStart") ?? coreStart
            let activeEnd = frame(global, "activeFrameEndExclusive") ?? coreEnd

            let dynamicGroup = clip["dynamic"] as? [String: Any] ?? [:]
            let staticGroup = clip["static"] as? [String: Any] ?? [:]
            let ownStatic = try tensors(staticGroup["tensors"])
            let staticTensors = ownStatic.isEmpty ? sharedStaticTensors : ownStatic
            let staticCount = ownStatic.isEmpty
                ? sharedStaticCount
                : try checkedCount((staticGroup["count"] as? NSNumber)?.intValue ?? 0, ownStatic, "a clip's static group")
            let dynamic = try tensors(dynamicGroup["tensors"])
            let dynamicCount = try checkedCount((dynamicGroup["count"] as? NSNumber)?.intValue ?? dynamic["means"]?.rows ?? 0, dynamic, "a clip's dynamic group")

            for key in Self.staticKeys + Self.motionKeys where dynamic[key] == nil && dynamicCount > 0
            {
                throw TrigsbinError.badManifest("clip \(clip["id"] ?? "?") has no \(key)")
            }
            for key in Self.staticKeys where staticTensors[key] == nil && staticCount > 0
            {
                throw TrigsbinError.badManifest("the static group has no \(key)")
            }

            let coefficients = [dynamic["shN"], staticTensors["shN"]].compactMap { $0 }.map { $0.shape.count > 1 ? $0.shape[1] : 0 }.max() ?? 0
            clips.append(Clip(id: clip["id"] as? String ?? "clip \(clips.count)",
                              coreFrames: coreStart ..< max(coreEnd, coreStart),
                              activeFrames: activeStart ..< max(activeEnd, activeStart),
                              timeOrigin: Double(frame(training, "globalFrameStart") ?? activeStart) / frameRate,
                              dynamicCount: dynamicCount,
                              staticCount: staticCount,
                              shCoefficients: coefficients,
                              dynamic: dynamic,
                              staticTensors: staticTensors))
        }
        guard !clips.isEmpty else { throw TrigsbinError.badManifest("no clips") }
        self.clips = clips.sorted { $0.coreFrames.lowerBound < $1.coreFrames.lowerBound }

        let lastFrame = self.clips.map { $0.coreFrames.upperBound }.max() ?? 0
        self.frameCount = max((timeline["totalFrames"] as? NSNumber)?.intValue ?? lastFrame, 1)
    }

    /// The clip showing global frame `frame`: the one whose core range holds it, else the nearest.
    func clipIndex(atFrame frame: Int) -> Int
    {
        if let index = clips.firstIndex(where: { $0.coreFrames.contains(frame) }) { return index }
        if let index = clips.firstIndex(where: { $0.activeFrames.contains(frame) }) { return index }
        return clips.indices.min { distance(clips[$0].coreFrames, frame) < distance(clips[$1].coreFrames, frame) } ?? 0
    }

    private func distance(_ range: Range<Int>, _ frame: Int) -> Int
    {
        frame < range.lowerBound ? range.lowerBound - frame : max(0, frame - range.upperBound + 1)
    }
}

enum TrigsbinError: Error, CustomStringConvertible
{
    case notTrigsbin
    case badManifest(String)
    case shortRead(String)

    var description: String
    {
        switch self
        {
        case .notTrigsbin: return "Not a .trigsbin file"
        case .badManifest(let reason): return "The .trigsbin manifest is unusable: \(reason)"
        case .shortRead(let tensor): return "The .trigsbin file ends inside \(tensor)"
        }
    }
}
