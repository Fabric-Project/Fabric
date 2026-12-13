//
//  SplatReaderTests.swift
//  Fabric
//

import XCTest
@testable import Fabric
import simd

final class SplatReaderTests: XCTestCase
{
    // MARK: - PLY

    func testPLYReadsGaussians() throws
    {
        let scene = try SplatReader.read(data: makePLY(count: 3, restPerChannel: 15), format: .ply, orientation: .asStored)

        XCTAssertEqual(scene.count, 3)
        XCTAssertEqual(scene.shDegree, 3)
        XCTAssertEqual(scene.positions[3...5], [1, 2, 3])
        XCTAssertEqual(scene.scales[3], 0.2, accuracy: 1e-5)
        // rot_0 is w; normalized.
        XCTAssertEqual(Array(scene.rotations[0..<4]), [0, 0, 0, 1])
        // Sigmoid of logit 0.
        XCTAssertEqual(scene.colors[3], 0.5, accuracy: 1e-6)
        // 0.5 + C0 · f_dc.
        XCTAssertEqual(scene.colors[4], 0.5 + shC0 * 1, accuracy: 1e-6)
    }

    func testPLYRestIsChannelMajorInFileAndInterleavedInScene() throws
    {
        let scene = try SplatReader.read(data: makePLY(count: 2, restPerChannel: 15), format: .ply, orientation: .asStored)
        let k = 15
        // Splat 1, coefficient 4: red is f_rest_4, green f_rest_19, blue f_rest_34, each + 100.
        let base = (1 * k + 4) * 3
        XCTAssertEqual(floatFromHalfBits(scene.shRest[base + 0]), 104, accuracy: 0.1)
        XCTAssertEqual(floatFromHalfBits(scene.shRest[base + 1]), 119, accuracy: 0.1)
        XCTAssertEqual(floatFromHalfBits(scene.shRest[base + 2]), 134, accuracy: 0.1)
    }

    func testPLYDegreeFollowsRestCount()
    {
        XCTAssertEqual(try SplatReader.read(data: makePLY(count: 1, restPerChannel: 0), format: .ply).shDegree, 0)
        XCTAssertEqual(try SplatReader.read(data: makePLY(count: 1, restPerChannel: 3), format: .ply).shDegree, 1)
        XCTAssertEqual(try SplatReader.read(data: makePLY(count: 1, restPerChannel: 8), format: .ply).shDegree, 2)
    }

    func testPLYReadsASCII() throws
    {
        let data = Data("ply\nformat ascii 1.0\nelement vertex 1\nproperty float x\nproperty float y\nproperty float z\nend_header\n0 0 0\n".utf8)
        let scene = try SplatReader.read(data: data, format: .ply, orientation: .asStored)
        XCTAssertEqual(scene.count, 1)
        XCTAssertEqual(scene.positions, [0, 0, 0])
    }

    func testPLYPointCloudReadsAsSmallOpaqueSplats() throws
    {
        var data = Data("ply\nformat binary_little_endian 1.0\nelement vertex 1\nproperty float x\nproperty float y\nproperty float z\nproperty uchar red\nproperty uchar green\nproperty uchar blue\nend_header\n".utf8)
        [Float(1), 2, 3].withUnsafeBytes { data.append(contentsOf: $0) }
        data.append(contentsOf: [255, 0, 51])

        let scene = try SplatReader.read(data: data, format: .ply, orientation: .asStored)
        for (actual, expected) in zip(scene.colors, [Float(1), 0, 0.2, 1]) { XCTAssertEqual(actual, expected, accuracy: 1e-6) }
        XCTAssertEqual(scene.scales[0], PLYSplatReader.pointCloudScale)
    }

    func testPLYTruncatedThrows()
    {
        let data = makePLY(count: 2, restPerChannel: 0).dropLast(4)
        XCTAssertThrowsError(try SplatReader.read(data: Data(data), format: .ply))
    }

    // MARK: - .splat

    func testDotSplat() throws
    {
        var data = Data()
        [Float(1), 2, 3, 0.5, 0.25, 0.125].withUnsafeBytes { data.append(contentsOf: $0) }
        data.append(contentsOf: [255, 128, 0, 51])
        // w = 255 - 128, others 128 (zero): identity.
        data.append(contentsOf: [255, 128, 128, 128])

        let scene = try SplatReader.read(data: data, format: .splat, orientation: .asStored)
        XCTAssertEqual(scene.count, 1)
        XCTAssertEqual(scene.positions, [1, 2, 3])
        XCTAssertEqual(scene.scales, [0.5, 0.25, 0.125])
        XCTAssertEqual(scene.colors[3], 0.2, accuracy: 1e-6)
        XCTAssertEqual(scene.rotations, [0, 0, 0, 1])
    }

    func testDotSplatPartialRecordThrows()
    {
        XCTAssertThrowsError(try SplatReader.read(data: Data(count: 33), format: .splat))
    }

    // MARK: - SPZ

    func makeSPZ(version: UInt32) -> Data
    {
        var data = Data()
        func append<T>(_ value: T) { withUnsafeBytes(of: value) { data.append(contentsOf: $0) } }
        append(SPZReader.magic)
        append(version)
        append(UInt32(1))       // points
        data.append(1)          // SH degree
        data.append(12)         // fractional bits
        data.append(1)          // flags: antialiased
        data.append(0)
        // Position (1.0, -2.0, 0.5) in 24-bit fixed point with 12 fractional bits.
        for value in [Float(1), -2, 0.5]
        {
            let fixed = Int32(value * 4096)
            data.append(contentsOf: [UInt8(truncatingIfNeeded: fixed), UInt8(truncatingIfNeeded: fixed >> 8), UInt8(truncatingIfNeeded: fixed >> 16)])
        }
        data.append(255)                       // alpha
        data.append(contentsOf: [128, 128, 128]) // color
        data.append(contentsOf: [160, 160, 160]) // scale: 160/16 - 10 = 0 -> 1
        if version >= 3
        {
            // Largest is w (index 3); x, y, z all zero.
            append(UInt32(3) << 30)
        }
        else
        {
            data.append(contentsOf: [128, 128, 128])
        }
        data.append(contentsOf: [128, 128, 128, 192, 192, 192, 64, 64, 64]) // SH: 0, 0.5, -0.5
        return data
    }

    func testSPZVersion3() throws
    {
        let scene = try SplatReader.read(data: makeSPZ(version: 3), format: .spz, orientation: .automatic)
        XCTAssertEqual(scene.count, 1)
        XCTAssertTrue(scene.antialiased)
        XCTAssertEqual(scene.shDegree, 1)
        // SPZ is already y-up: Auto doesn't flip it.
        XCTAssertEqual(scene.positions, [1, -2, 0.5])
        XCTAssertEqual(scene.scales[0], 1, accuracy: 1e-6)
        XCTAssertEqual(scene.colors[3], 1, accuracy: 1e-6)
        XCTAssertEqual(scene.rotations[3], 1, accuracy: 1e-6)
        XCTAssertEqual(floatFromHalfBits(scene.shRest[3]), 0.5, accuracy: 1e-3)
        XCTAssertEqual(floatFromHalfBits(scene.shRest[6]), -0.5, accuracy: 1e-3)
    }

    func testSPZVersion2FirstThreeRotation() throws
    {
        let scene = try SplatReader.read(data: makeSPZ(version: 2), format: .spz)
        XCTAssertEqual(scene.rotations[3], 1, accuracy: 0.02)
    }

    func testSPZSmallestThreeRecoversQuaternion()
    {
        // x largest; y = +1/√2·(511/511) with sign 0; z and w zero. Packed from index 3 down:
        // w (bits 0-9), z (10-19), y (20-29), largest index 0 in bits 30-31.
        let packed: UInt32 = (0 << 30) | (511 << 20)
        let q = withUnsafeBytes(of: packed.littleEndian) { SPZReader.unpackSmallestThree($0.baseAddress!) }
        XCTAssertEqual(q.y, Float(0.5.squareRoot()), accuracy: 1e-5)
        XCTAssertEqual(q.x, Float(0.5.squareRoot()), accuracy: 1e-5)
        XCTAssertEqual(q.z, 0)
        XCTAssertEqual(q.w, 0)
    }

    func testSPZBadMagicThrows()
    {
        var data = makeSPZ(version: 3)
        data[0] = 0
        XCTAssertThrowsError(try SplatReader.read(data: data, format: .spz))
    }

    // MARK: - Transforms

    func testFlipYZTurnsPositionsAndRotations() throws
    {
        var scene = SplatScene(count: 1, shDegree: 1)
        scene.positions = [1, 2, 3]
        // 90° about Z: (0, 0, sin45, cos45).
        let s = Float(0.5.squareRoot())
        scene.rotations = [0, 0, s, s]
        scene.shRest = (0..<9).map { _ in halfBits(1) }
        scene.flipYZ()

        XCTAssertEqual(scene.positions, [1, -2, -3])

        // The flipped rotation equals F · R, F = diag(1, -1, -1).
        let q = simd_quatf(ix: scene.rotations[0], iy: scene.rotations[1], iz: scene.rotations[2], r: scene.rotations[3])
        let original = simd_quatf(angle: .pi / 2, axis: [0, 0, 1])
        let expected = simd_float3x3(diagonal: [1, -1, -1]) * simd_float3x3(original)
        let actual = simd_float3x3(q)
        for c in 0..<3 { for r in 0..<3 { XCTAssertEqual(actual[c][r], expected[c][r], accuracy: 1e-5) } }

        // Band 1 is y, z, x: y and z flip.
        XCTAssertEqual(floatFromHalfBits(scene.shRest[0]), -1)
        XCTAssertEqual(floatFromHalfBits(scene.shRest[3]), -1)
        XCTAssertEqual(floatFromHalfBits(scene.shRest[6]), 1)
    }

    func testPruneDropsFaintSplats()
    {
        var scene = SplatScene(count: 3, shDegree: 1)
        scene.colors = [0, 0, 0, 0.01, 1, 1, 1, 0.5, 0, 0, 0, 0.001]
        scene.positions = [0, 0, 0, 7, 8, 9, 0, 0, 0]
        scene.shRest = (0..<27).map { halfBits(Float($0)) }
        scene.prune(minimumOpacity: 0.02)

        XCTAssertEqual(scene.count, 1)
        XCTAssertEqual(scene.positions, [7, 8, 9])
        XCTAssertEqual(scene.shRest.count, 9)
        XCTAssertEqual(floatFromHalfBits(scene.shRest[0]), 9)
    }

    func testLimitSHDegreeKeepsLowBands()
    {
        var scene = SplatScene(count: 2, shDegree: 3)
        scene.shRest = (0..<90).map { halfBits(Float($0)) }
        scene.limitSHDegree(to: 1)

        XCTAssertEqual(scene.shDegree, 1)
        XCTAssertEqual(scene.shRest.count, 18)
        // Splat 1's first coefficient was at 45.
        XCTAssertEqual(floatFromHalfBits(scene.shRest[9]), 45)
    }

    func testHalfRoundTrip()
    {
        for value: Float in [0, 1, -1, 0.5, 65504, 1e-5, -3.14159, 1e-8]
        {
            let tolerance = max(abs(value) * 1e-3, 6e-8)
            XCTAssertEqual(floatFromHalfBits(halfBits(value)), value, accuracy: tolerance, "\(value)")
        }
        XCTAssertEqual(floatFromHalfBits(halfBits(1e6)), .infinity)
    }
}
