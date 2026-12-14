//
//  Splat4DTimelineTests.swift
//  Fabric
//

import XCTest
@testable import Fabric
import Metal
import Satin
import simd

/// .splat4d playback against reference frames from a port of splats4D's own decoder
/// (the Splat repository's Tools/splat4d_reference.py), when TestData has them.
final class Splat4DTimelineTests: XCTestCase
{
    private static var testData: URL
    {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "TestData")
    }

    static func sample() throws -> URL
    {
        let url = testData.appending(path: "flame.splat4d")
        guard FileManager.default.fileExists(atPath: url.path) else { throw XCTSkip("No flame.splat4d in TestData") }
        return url
    }

    func testHeaderAndStaticSection() throws
    {
        let file = try Splat4DFile(url: try Self.sample())
        XCTAssertEqual(file.count, 333_824)
        XCTAssertEqual(file.frameCount, 40)
        XCTAssertEqual(file.frameRate, 20)
        XCTAssertEqual(file.gops.count, 2)
        // The header's own tally of dynamic splats per attribute: pos, rot, rgb, alpha, scale.
        XCTAssertEqual(file.dynamicCounts, [279_810, 329_044, 0, 122_934, 0])
        XCTAssertEqual(file.gopIndex(atFrame: 29), 0)
        XCTAssertEqual(file.gopIndex(atFrame: 30), 1)
    }

    /// Every splat of frames at both GOPs' starts, middles and ends, against the reference decoder.
    func testFramesMatchTheReferenceDecoder() throws
    {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("No Metal device") }
        let file = try Splat4DFile(url: try Self.sample())
        let player = try Splat4DTimelinePlayer(file: file, device: device, orientation: .asStored, budget: 1 << 30)
        let queue = try XCTUnwrap(device.makeCommandQueue())

        for frame in [0, 17, 29, 30, 39]
        {
            let referenceURL = Self.testData.appending(path: "flame.frame\(frame).splat")
            guard FileManager.default.fileExists(atPath: referenceURL.path) else
            {
                throw XCTSkip("No reference frames: run the Splat repository's Tools/splat4d_reference.py TestData/flame.splat4d 0 17 29 30 39")
            }
            let reference = try DotSplatReader.read(Data(contentsOf: referenceURL))

            let segment = try Splat4DSegment.load(file: file, index: file.gopIndex(atFrame: frame), device: device)
            let commands = try XCTUnwrap(queue.makeCommandBuffer())
            let decoded = try player.rebuild(segment, frame: frame, commandBuffer: commands, allocator: GPUAllocator(device: device))
            commands.commit()
            commands.waitUntilCompleted()
            XCTAssertNil(commands.error)

            let positions = try read(decoded.points.attribute(.position), device: device, queue: queue)
            let scales = try read(decoded.points.attribute(SplatPoints.scaleKey), device: device, queue: queue)
            let colors = try read(decoded.points.attribute(.color), device: device, queue: queue)
            let rotations = try read(decoded.points.attribute(SplatPoints.rotationKey), device: device, queue: queue)

            var worst = (position: Float(0), scale: Float(0), color: Float(0), rotation: Float(0))
            for i in 0 ..< file.count
            {
                for c in 0 ..< 3
                {
                    worst.position = max(worst.position, abs(positions.float(i, c) - reference.positions[i * 3 + c]))
                    let expected = reference.scales[i * 3 + c]
                    worst.scale = max(worst.scale, abs(scales.float(i, c) - expected) / max(expected, 1e-12))
                }
                for c in 0 ..< 4
                {
                    worst.color = max(worst.color, abs(colors.float(i, c) - reference.colors[i * 4 + c]))
                    worst.rotation = max(worst.rotation, abs(rotations.float(i, c) - reference.rotations[i * 4 + c]))
                }
            }
            XCTAssertLessThan(worst.position, 1e-4, "frame \(frame) positions")
            XCTAssertLessThan(worst.scale, 1e-5, "frame \(frame) scales")
            XCTAssertLessThan(worst.color, 1e-6, "frame \(frame) colors and opacity")
            XCTAssertLessThan(worst.rotation, 1e-5, "frame \(frame) rotations")
        }
    }

    /// Time picks the GOP, and only GOPs that are played are read.
    func testPlayingStreamsGOPs() throws
    {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("No Metal device") }
        let file = try Splat4DFile(url: try Self.sample())
        let player = try Splat4DTimelinePlayer(file: file, device: device, orientation: .automatic, budget: 1 << 30)
        XCTAssertEqual(player.duration, 2)
        XCTAssertEqual(player.segmentIndex(at: 1.45), 0)
        XCTAssertEqual(player.segmentIndex(at: 1.5), 1)

        let queue = try XCTUnwrap(device.makeCommandQueue())
        let allocator = GPUAllocator(device: device)
        let deadline = Date().addingTimeInterval(10)
        var frame: SplatTimelineFrame?
        while frame == nil, Date() < deadline
        {
            let commands = try XCTUnwrap(queue.makeCommandBuffer())
            frame = try player.frame(at: 1.6, policy: .asynchronous, commandBuffer: commands, allocator: allocator)
            commands.commit()
            if frame == nil { Thread.sleep(forTimeInterval: 0.01) }
        }
        let shown = try XCTUnwrap(frame, "GOP 1 didn't load in time")
        XCTAssertEqual(shown.count, 333_824)
        XCTAssertNil(shown.points.attribute(SplatPoints.shKey))
        XCTAssertTrue(player.cache.isResident(1))
        XCTAssertFalse(player.cache.isResident(0), "GOP 0 was never asked for")
    }

    /// Center & Fit is the plain scene, moved and scaled, whether or not it's turned y-up.
    func testCenterAndFit() throws
    {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("No Metal device") }
        let file = try Splat4DFile(url: try Self.sample())
        let queue = try XCTUnwrap(device.makeCommandQueue())
        let segment = try Splat4DSegment.load(file: file, index: 0, device: device)
        for orientation in [SplatOrientation.asStored, .automatic]
        {
            func values(_ centerAndFit: Bool) throws -> (positions: [Float], scales: [Float])
            {
                let player = try Splat4DTimelinePlayer(file: file, device: device, orientation: orientation, centerAndFit: centerAndFit, budget: 1 << 30)
                let commands = try XCTUnwrap(queue.makeCommandBuffer())
                let points = try player.rebuild(segment, frame: 0, commandBuffer: commands, allocator: GPUAllocator(device: device)).points
                commands.commit()
                commands.waitUntilCompleted()
                func floats(_ key: AttributeName) throws -> [Float]
                {
                    let readback = try self.read(points.attribute(key), device: device, queue: queue)
                    return (0 ..< points.count).flatMap { i in (0 ..< 3).map { readback.float(i, $0) } }
                }
                return (try floats(.position), try floats(SplatPoints.scaleKey))
            }
            let plain = try values(false), fitted = try values(true)
            let fit = PointsFit(positions: plain.positions, trimming: PointsFit.splatTrimming)
            var expected = plain.positions
            fit.apply(to: &expected)
            XCTAssertNotEqual(fit, .identity)
            XCTAssertLessThan(zip(expected, fitted.positions).map { abs($0 - $1) }.max() ?? 1, 1e-4)
            XCTAssertLessThan(zip(plain.scales, fitted.scales).map { abs($0 * fit.scale - $1) }.max() ?? 1, 1e-5)
        }
    }

    // MARK: - Readback

    private struct Readback
    {
        let buffer: MTLBuffer
        let stride: Int

        func float(_ element: Int, _ component: Int) -> Float
        {
            (UnsafeRawPointer(buffer.contents()) + element * stride + component * 4).load(as: Float.self)
        }
    }

    private func read(_ attribute: PublishedAttribute?, device: MTLDevice, queue: MTLCommandQueue) throws -> Readback
    {
        let attribute = try XCTUnwrap(attribute)
        let shared = try XCTUnwrap(device.makeBuffer(length: attribute.buffer.length, options: .storageModeShared))
        let commands = try XCTUnwrap(queue.makeCommandBuffer())
        let blit = try XCTUnwrap(commands.makeBlitCommandEncoder())
        blit.copy(from: attribute.buffer, sourceOffset: 0, to: shared, destinationOffset: 0, size: attribute.buffer.length)
        blit.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        return Readback(buffer: shared, stride: attribute.layout.byteStride)
    }
}
