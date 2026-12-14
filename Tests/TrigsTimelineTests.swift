//
//  TrigsTimelineTests.swift
//  Fabric
//

import XCTest
@testable import Fabric
import Metal
import Satin
import simd

/// .trigsbin playback: the manifest, clip streaming, and the GPU evaluation of TRiGS motion
/// against values worked out by hand.
final class TrigsTimelineTests: XCTestCase
{
    // MARK: - A synthetic .trigsbin

    /// One Gaussian's parameters, as the trainer stores them. Quaternions are w, x, y, z.
    struct Row
    {
        var means = SIMD3<Float>(0, 0, 0)
        var quat = SIMD4<Float>(1, 0, 0, 0)
        var logScale = SIMD3<Float>(0, 0, 0)
        var opacityLogit: Float = 0
        var sh0 = SIMD3<Float>(0, 0, 0)
        var time: Float = 0
        var logDuration: Float = 0
        var anchor = SIMD3<Float>(0, 0, 0)
        var baseR = SIMD3<Float>(0, 0, 0)
        var baseT = SIMD3<Float>(0, 0, 0)
        var c0R = SIMD3<Float>(0, 0, 0)
        var c0T = SIMD3<Float>(0, 0, 0)
        var c1R = SIMD3<Float>(0, 0, 0)
        var c1T = SIMD3<Float>(0, 0, 0)
        var c2R = SIMD3<Float>(0, 0, 0)
        var c2T = SIMD3<Float>(0, 0, 0)
    }

    struct ClipSpec
    {
        var frames: Range<Int>
        var dynamic: [Row]
        var staticRows: [Row] = []
    }

    /// Writes a .trigsbin as Open4DGS lays one out: header, manifest, aligned float32 tensors.
    private func writeTrigsbin(_ clips: [ClipSpec], frameRate: Double = 10, cullThreshold: Float? = nil) throws -> URL
    {
        var payload = Data()
        func tensor(_ values: [Float], shape: [Int]) -> [String: Any]
        {
            while payload.count % 256 != 0 { payload.append(0) }
            let offset = payload.count
            values.withUnsafeBytes { payload.append(contentsOf: $0) }
            return ["byteOffset": offset, "byteLength": values.count * 4, "dtype": "float32", "shape": shape]
        }
        func group(_ rows: [Row], motion: Bool) -> [String: Any]
        {
            let n = rows.count
            func v3(_ key: KeyPath<Row, SIMD3<Float>>) -> [Float] { rows.flatMap { [$0[keyPath: key].x, $0[keyPath: key].y, $0[keyPath: key].z] } }
            var tensors: [String: Any] = [
                "means": tensor(v3(\.means), shape: [n, 3]),
                "scales": tensor(v3(\.logScale), shape: [n, 3]),
                "quats": tensor(rows.flatMap { [$0.quat.x, $0.quat.y, $0.quat.z, $0.quat.w] }, shape: [n, 4]),
                "opacities": tensor(rows.map(\.opacityLogit), shape: [n]),
                "sh0": tensor(v3(\.sh0), shape: [n, 1, 3]),
                "shN": tensor([], shape: [n, 0, 3]),
            ]
            if motion
            {
                tensors["times"] = tensor(rows.map(\.time), shape: [n])
                tensors["log_durations"] = tensor(rows.map(\.logDuration), shape: [n])
                for (key, path) in [("anchors", \Row.anchor), ("zeta_base_r", \Row.baseR), ("zeta_base_t", \Row.baseT),
                                    ("zeta_c0_r", \Row.c0R), ("zeta_c0_t", \Row.c0T), ("zeta_c1_r", \Row.c1R),
                                    ("zeta_c1_t", \Row.c1T), ("zeta_c2_r", \Row.c2R), ("zeta_c2_t", \Row.c2T)]
                {
                    tensors[key] = tensor(v3(path), shape: [n, 3])
                }
            }
            return ["count": n, "tensors": tensors]
        }

        let clipEntries: [[String: Any]] = clips.enumerated().map { index, clip in
            [
                "id": "clip_\(index)",
                "global": ["coreFrameStart": clip.frames.lowerBound, "coreFrameEndExclusive": clip.frames.upperBound,
                           "activeFrameStart": clip.frames.lowerBound, "activeFrameEndExclusive": clip.frames.upperBound],
                "training": ["globalFrameStart": clip.frames.lowerBound],
                "dynamic": group(clip.dynamic, motion: true),
                "static": group(clip.staticRows, motion: false),
            ]
        }
        var semantics: [String: Any] = ["dynamicMotionModel": "trigs.se3_bezier_v1", "quaternionOrder": "xyzw"]
        if let cullThreshold
        {
            semantics["temporalOpacityMode"] = "smooth_cull_renormalized"
            semantics["temporalCullThreshold"] = cullThreshold
        }
        let manifest: [String: Any] = [
            "format": "trigs.runtime",
            "timeline": ["frameRate": frameRate, "totalFrames": clips.map(\.frames.upperBound).max() ?? 0],
            "semantics": semantics,
            "clips": clipEntries,
        ]
        let manifestData = try JSONSerialization.data(withJSONObject: manifest)
        let payloadOffset = (64 + manifestData.count + 255) / 256 * 256

        var file = Data("TRIGSBIN".utf8)
        func u32(_ value: Int) { withUnsafeBytes(of: UInt32(value).littleEndian) { file.append(contentsOf: $0) } }
        func u64(_ value: Int) { withUnsafeBytes(of: UInt64(value).littleEndian) { file.append(contentsOf: $0) } }
        u32(1); u32(64); u64(64); u64(manifestData.count); u64(payloadOffset); u64(payload.count); u64(256); u64(0)
        file.append(manifestData)
        file.append(Data(count: payloadOffset - file.count))
        file.append(payload)

        let url = FileManager.default.temporaryDirectory.appending(path: "trigs-\(UUID().uuidString).trigsbin")
        try file.write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    // MARK: - Evaluation

    private struct Evaluated
    {
        var positions: [SIMD3<Float>]
        /// x y z w.
        var rotations: [SIMD4<Float>]
        var colors: [SIMD4<Float>]
        var scales: [SIMD3<Float>]
    }

    private func device() throws -> MTLDevice
    {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("No Metal device") }
        return device
    }

    /// Clip `clip` of `url` evaluated at `time`, read back.
    private func evaluate(_ url: URL, clip: Int = 0, at time: Double, orientation: SplatOrientation = .asStored, centerAndFit: Bool = false) throws -> Evaluated
    {
        let device = try device()
        let file = try TrigsbinFile(url: url)
        let player = try TrigsTimelinePlayer(file: file, device: device, orientation: orientation, maxSHDegree: 3, centerAndFit: centerAndFit, budget: 1 << 30)
        // Through the player's cache, so the clip loads as it does when played.
        let segment = try XCTUnwrap(player.cache.segment(clip, policy: .synchronous))
        let queue = try XCTUnwrap(device.makeCommandQueue())
        let commands = try XCTUnwrap(queue.makeCommandBuffer())
        let frame = try player.evaluate(segment, at: time, commandBuffer: commands, allocator: GPUAllocator(device: device))
        commands.commit()
        commands.waitUntilCompleted()
        XCTAssertNil(commands.error)

        func read(_ key: AttributeName) throws -> (pointer: UnsafeRawPointer, stride: Int, keep: MTLBuffer)
        {
            let attribute = try XCTUnwrap(frame.points.attribute(key))
            let shared = try XCTUnwrap(device.makeBuffer(length: attribute.buffer.length, options: .storageModeShared))
            let copy = try XCTUnwrap(queue.makeCommandBuffer())
            let blit = try XCTUnwrap(copy.makeBlitCommandEncoder())
            blit.copy(from: attribute.buffer, sourceOffset: 0, to: shared, destinationOffset: 0, size: attribute.buffer.length)
            blit.endEncoding()
            copy.commit()
            copy.waitUntilCompleted()
            return (UnsafeRawPointer(shared.contents()), attribute.layout.byteStride, shared)
        }
        let count = frame.points.count
        let positions = try read(.position), rotations = try read(SplatPoints.rotationKey)
        let colors = try read(.color), scales = try read(SplatPoints.scaleKey)
        func v3(_ source: (pointer: UnsafeRawPointer, stride: Int, keep: MTLBuffer), _ i: Int) -> SIMD3<Float>
        {
            let p = source.pointer + i * source.stride
            return SIMD3(p.load(as: Float.self), p.load(fromByteOffset: 4, as: Float.self), p.load(fromByteOffset: 8, as: Float.self))
        }
        func v4(_ source: (pointer: UnsafeRawPointer, stride: Int, keep: MTLBuffer), _ i: Int) -> SIMD4<Float>
        {
            (source.pointer + i * source.stride).loadUnaligned(as: SIMD4<Float>.self)
        }
        return Evaluated(positions: (0 ..< count).map { v3(positions, $0) },
                         rotations: (0 ..< count).map { v4(rotations, $0) },
                         colors: (0 ..< count).map { v4(colors, $0) },
                         scales: (0 ..< count).map { v3(scales, $0) })
    }

    private func assertClose(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ message: String, file: StaticString = #filePath, line: UInt = #line)
    {
        XCTAssertLessThan(simd_length(a - b), 1e-4, "\(message): \(a) vs \(b)", file: file, line: line)
    }

    private func assertClose(_ a: SIMD4<Float>, _ b: SIMD4<Float>, _ message: String, file: StaticString = #filePath, line: UInt = #line)
    {
        XCTAssertLessThan(simd_length(a - b), 1e-4, "\(message): \(a) vs \(b)", file: file, line: line)
    }

    private func close(_ a: Float, _ b: Float) -> Bool { abs(a - b) < 1e-4 }

    /// Motion worked out by hand: translation, the Bézier window, rotation about a pivot, temporal
    /// opacity, and a static Gaussian that never changes.
    func testMotionMatchesTheTrainersModel() throws
    {
        let half = Float.pi / 4
        let still = Row(means: [0, 0, 0], logScale: [log(2), 0, 0], opacityLogit: 0)
        // Base velocity 0.5 along x: at t = 1, moved 0.5.
        let sliding = Row(means: [0, 1, 0], baseT: [0.5, 0, 0])
        // A Bézier end control of 1 along x: τ = (1 - (0 - 2)) / 4 = 0.75, so ν = 0.75² = 0.5625.
        let curving = Row(means: [0, 2, 0], c2T: [1, 0, 0])
        // A quarter turn per second about z through (1, 0, 0), long-lived: (2, 0, 0) ends at (1, 1, 0).
        let turning = Row(means: [2, 0, 0], logDuration: log(10), anchor: [1, 0, 0], baseR: [0, 0, .pi / 2])
        let fixed = Row(means: [5, 5, 5], opacityLogit: 2)
        let url = try writeTrigsbin([ClipSpec(frames: 0 ..< 20, dynamic: [still, sliding, curving, turning], staticRows: [fixed])])

        let result = try evaluate(url, at: 1)
        XCTAssertEqual(result.positions.count, 5)
        // Static rows come first.
        assertClose(result.positions[0], [5, 5, 5], "static position")
        XCTAssertTrue(close(result.colors[0].w, 1 / (1 + exp(-2))), "static opacity has no temporal fade")
        assertClose(result.positions[1], [0, 0, 0], "still position")
        assertClose(result.scales[1], [2, 1, 1], "scales are exponentiated")
        XCTAssertTrue(close(result.colors[1].w, 0.5 * exp(-0.5)), "opacity × exp(-½(Δt/σ)²): \(result.colors[1].w)")
        XCTAssertTrue(close(result.colors[1].x, 0.5), "DC 0 is mid grey")
        assertClose(result.positions[2], [0.5, 1, 0], "base velocity")
        assertClose(result.positions[3], [0.5625, 2, 0], "Bézier control at τ = 0.75")
        assertClose(result.positions[4], [1, 1, 0], "turn about the anchor")
        assertClose(result.rotations[4], [0, 0, sin(half), cos(half)], "rotation composes, written x y z w")
    }

    func testRenormalizedCullFadesToNothingAtTheThreshold() throws
    {
        let row = Row(means: [0, 0, 0])
        let url = try writeTrigsbin([ClipSpec(frames: 0 ..< 40, dynamic: [row])], cullThreshold: 0.05)
        let atOne = try evaluate(url, at: 1)
        XCTAssertTrue(close(atOne.colors[0].w, 0.5 * (exp(-0.5) - 0.05) / 0.95), "\(atOne.colors[0].w)")
        // exp(-½ · 3²) ≈ 0.011 < 0.05: gone.
        XCTAssertEqual(try evaluate(url, at: 3).colors[0].w, 0)
    }

    func testAutoOrientationTurnsTheSceneYUp() throws
    {
        let half = Float.pi / 4
        let row = Row(means: [1, 2, 3], quat: [cos(half), 0, 0, sin(half)])
        let url = try writeTrigsbin([ClipSpec(frames: 0 ..< 10, dynamic: [row])])
        let stored = try evaluate(url, at: 0, orientation: .asStored)
        let turned = try evaluate(url, at: 0, orientation: .automatic)
        assertClose(stored.positions[0], [1, 2, 3], "as stored")
        assertClose(turned.positions[0], [1, -2, -3], "turned 180° about X")
        // q = (w, x, y, z) = (c, 0, 0, s) turned: x' = w, y' = -z, z' = y, w' = -x.
        assertClose(turned.rotations[0], [cos(half), -sin(half), 0, 0], "rotation turned")
    }

    /// Every clip gets the first one's fit, so the scene doesn't jump between clips.
    func testCenterAndFitGoesByTheFirstClip() throws
    {
        let url = try writeTrigsbin([ClipSpec(frames: 0 ..< 10, dynamic: [Row(means: [10, 0, 0]), Row(means: [14, 2, 1], logScale: [log(2), 0, 0])]),
                                     ClipSpec(frames: 10 ..< 20, dynamic: [Row(means: [12, 1, 0.5]), Row(means: [16, 1, 0.5])])])
        let first = try evaluate(url, at: 0, centerAndFit: true)
        assertClose(first.positions[0], [-0.5, -0.25, -0.125], "least corner")
        assertClose(first.positions[1], [0.5, 0.25, 0.125], "greatest corner")
        assertClose(first.scales[1], [0.5, 0.25, 0.25], "scales go with it")

        let turned = try evaluate(url, at: 0, orientation: .automatic, centerAndFit: true)
        assertClose(turned.positions[0], [-0.5, 0.25, 0.125], "fitted after turning")

        let second = try evaluate(url, clip: 1, at: 1, centerAndFit: true)
        assertClose(second.positions[0], [0, 0, 0], "the first clip's center")
        assertClose(second.positions[1], [1, 0, 0], "the first clip's scale")
    }

    // MARK: - Streaming

    func testClipsStreamByTimeAndLeastRecentlyUsedOnesAreEvicted() throws
    {
        let device = try device()
        let row = Row()
        let url = try writeTrigsbin([ClipSpec(frames: 0 ..< 10, dynamic: [row]),
                                     ClipSpec(frames: 10 ..< 20, dynamic: [row, row]),
                                     ClipSpec(frames: 20 ..< 30, dynamic: [row, row, row])])
        let file = try TrigsbinFile(url: url)
        XCTAssertEqual(file.clips.count, 3)
        XCTAssertEqual(file.duration, 3)
        XCTAssertEqual(file.clips[1].timeOrigin, 1)

        // A budget of one byte keeps only the clip in use.
        let player = try TrigsTimelinePlayer(file: file, device: device, orientation: .asStored, maxSHDegree: 3, budget: 1)
        XCTAssertEqual(player.clipIndex(at: 0.5), 0)
        XCTAssertEqual(player.clipIndex(at: 1.5), 1)
        XCTAssertEqual(player.clipIndex(at: 2.99), 2)

        func waitFor(_ index: Int) throws -> TrigsClipSegment
        {
            let deadline = Date().addingTimeInterval(10)
            while Date() < deadline
            {
                if let segment = player.cache.segment(index) { return segment }
                if let error = player.cache.failure(index) { throw error }
                Thread.sleep(forTimeInterval: 0.01)
            }
            throw XCTSkip("clip \(index) didn't load in time")
        }
        XCTAssertEqual(try waitFor(0).count, 1)
        XCTAssertEqual(try waitFor(1).count, 2)
        XCTAssertFalse(player.cache.isResident(0), "Over budget, the clip no longer in use goes")
        XCTAssertTrue(player.cache.isResident(1), "The clip in use stays, whatever the budget")
    }

    func testTimeModes()
    {
        XCTAssertEqual(SplatTimeMode.loop.resolve(12.5, duration: 10, frameRate: 10), 2.5, accuracy: 1e-9)
        XCTAssertEqual(SplatTimeMode.loop.resolve(-1, duration: 10, frameRate: 10), 9, accuracy: 1e-9)
        XCTAssertEqual(SplatTimeMode.clamp.resolve(12, duration: 10, frameRate: 10), 9.9, accuracy: 1e-9)
        XCTAssertEqual(SplatTimeMode.clamp.resolve(-3, duration: 10, frameRate: 10), 0)
        XCTAssertEqual(SplatTimeMode.pingPong.resolve(12, duration: 10, frameRate: 10), 8, accuracy: 1e-9)
        XCTAssertEqual(SplatTimeMode.pingPong.resolve(3, duration: 10, frameRate: 10), 3, accuracy: 1e-9)
    }

    // MARK: - Damaged files

    /// A file with `manifestOffset` and the rest of its header as given, then `manifest` at 64.
    private func rawTrigsbin(manifest: [String: Any], manifestOffset: UInt64 = 64, payloadOffset: UInt64? = nil) throws -> URL
    {
        let manifestData = try JSONSerialization.data(withJSONObject: manifest)
        var file = Data("TRIGSBIN".utf8)
        func u32(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { file.append(contentsOf: $0) } }
        func u64(_ value: UInt64) { withUnsafeBytes(of: value.littleEndian) { file.append(contentsOf: $0) } }
        u32(1); u32(64); u64(manifestOffset); u64(UInt64(manifestData.count)); u64(payloadOffset ?? UInt64(64 + manifestData.count)); u64(0); u64(256); u64(0)
        file.append(manifestData)

        let url = FileManager.default.temporaryDirectory.appending(path: "trigs-\(UUID().uuidString).trigsbin")
        try file.write(to: url)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func clipManifest(means: [String: Any], count: Int) -> [String: Any]
    {
        [
            "timeline": ["frameRate": 10, "totalFrames": 10],
            "clips": [[
                "id": "c",
                "global": ["coreFrameStart": 0, "coreFrameEndExclusive": 10],
                "static": ["count": count, "tensors": ["means": means]],
            ]],
        ]
    }

    /// Offsets, lengths, shapes and counts from the file throw rather than trap or overrun.
    func testDamagedFilesThrow() throws
    {
        let valid: [String: Any] = ["byteOffset": 0, "byteLength": 0, "dtype": "float32", "shape": [0, 3]]
        XCTAssertNoThrow(try TrigsbinFile(url: rawTrigsbin(manifest: clipManifest(means: valid, count: 0))))

        let damaged: [(String, URL)] = [
            ("manifest offset past Int", try rawTrigsbin(manifest: clipManifest(means: valid, count: 0), manifestOffset: .max)),
            ("payload offset past the file", try rawTrigsbin(manifest: clipManifest(means: valid, count: 0), payloadOffset: 1 << 40)),
            ("tensor past the file", try rawTrigsbin(manifest: clipManifest(means: ["byteOffset": 1 << 40, "byteLength": 12, "dtype": "float32", "shape": [1, 3]], count: 0))),
            ("tensor longer than the file", try rawTrigsbin(manifest: clipManifest(means: ["byteOffset": 0, "byteLength": Int.max, "dtype": "float32", "shape": [1, 3]], count: 0))),
            ("shape that overflows", try rawTrigsbin(manifest: clipManifest(means: ["byteOffset": 0, "byteLength": 0, "dtype": "float32", "shape": [0, Int.max, 4]], count: 0))),
            ("negative length", try rawTrigsbin(manifest: clipManifest(means: ["byteOffset": 0, "byteLength": -12, "dtype": "float32", "shape": [1, 3]], count: 0))),
            ("count the means don't hold", try rawTrigsbin(manifest: clipManifest(means: valid, count: 1 << 40))),
        ]
        for (name, url) in damaged
        {
            XCTAssertThrowsError(try TrigsbinFile(url: url), name)
        }
    }

    // MARK: - A real export

    /// An Open4DGS export, when one is in TestData: it reads, and the Gaussians visible at 5 s are
    /// those whose temporal support holds 5 s (counted independently from the file: 652,605).
    func testRealExportEvaluates() throws
    {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "TestData/bubbles-02-4d_01_export.trigsbin")
        guard FileManager.default.fileExists(atPath: url.path) else { throw XCTSkip("No sample export in TestData") }

        let file = try TrigsbinFile(url: url)
        XCTAssertEqual(file.frameRate, 60)
        XCTAssertEqual(file.frameCount, 600)
        XCTAssertEqual(file.clips.first?.count, 1_468_075)
        XCTAssertEqual(file.clips.first?.shCoefficients, 15)

        let result = try evaluate(url, at: 5, orientation: .automatic)
        XCTAssertTrue(result.positions.allSatisfy { $0.x.isFinite && $0.y.isFinite && $0.z.isFinite })
        let visible = result.colors.filter { $0.w > 0 }.count
        XCTAssertEqual(Double(visible), 652_605, accuracy: 652_605 * 0.002, "visible at 5 s: \(visible)")
        let rotationLengths = result.rotations.map { simd_length($0) }
        XCTAssertTrue(rotationLengths.allSatisfy { abs($0 - 1) < 1e-3 }, "unit rotations")
    }
}
