//
//  SOGReaderTests.swift
//  Fabric
//

import XCTest
@testable import Fabric
import simd

final class SOGReaderTests: XCTestCase
{
    private func read(_ data: Data, orientation: SplatOrientation = .asStored) throws -> SplatScene
    {
        try SplatReader.read(data: data, format: .sog, orientation: orientation)
    }

    private func assertRotation(_ scene: SplatScene, _ splat: Int, _ expected: SIMD4<Float>, line: UInt = #line)
    {
        for c in 0..<4 { XCTAssertEqual(scene.rotations[splat * 4 + c], expected[c], accuracy: 1e-5, "component \(c)", line: line) }
    }

    // MARK: - Both versions

    func testPositionsAreSixteenBitAndSymmetricLog() throws
    {
        for data in [SOGFixtures.version2, SOGFixtures.version3]
        {
            let scene = try read(data)
            XCTAssertEqual(scene.count, 3)
            let e = Float(M_E)
            let expected: [Float] = [
                // All 0: the minimums, -2, 0 and -1.
                -(e * e - 1), 0, -(e - 1),
                // All 65535: the maximums, 2, 1 and 1.
                e * e - 1, e - 1, e - 1,
                // 0x1234, 0x8000, 0x00FF.
                -(exp(2 - 4 * Float(0x1234) / 65535) - 1), exp(Float(0x8000) / 65535) - 1, -(exp(1 - 2 * Float(0xFF) / 65535) - 1),
            ]
            for i in 0..<9 { XCTAssertEqual(scene.positions[i], expected[i], accuracy: 1e-4, "value \(i)") }
        }
    }

    func testScalesAndColorsComeFromCodebooks() throws
    {
        for data in [SOGFixtures.version2, SOGFixtures.version3]
        {
            let scene = try read(data)
            for (i, byte) in [128, 0, 255, 0, 0, 0, 64, 128, 192].enumerated()
            {
                XCTAssertEqual(scene.scales[i], exp(SOGFixtures.codebook(byte)), accuracy: 1e-5)
            }
            for (splat, bytes) in [[128, 0, 255], [10, 20, 30], [0, 0, 0]].enumerated()
            {
                for c in 0..<3
                {
                    // Exact even where the splat's opacity byte is 0 or partial: never premultiplied.
                    XCTAssertEqual(scene.colors[splat * 4 + c], 0.5 + shC0 * SOGFixtures.codebook(bytes[c]), accuracy: 1e-6)
                }
            }
        }
    }

    func testAutoTurnsYUp() throws
    {
        let stored = try read(SOGFixtures.version2)
        let turned = try read(SOGFixtures.version2, orientation: .automatic)
        XCTAssertEqual(turned.positions[3], stored.positions[3])
        XCTAssertEqual(turned.positions[4], -stored.positions[4])
        XCTAssertEqual(turned.positions[5], -stored.positions[5])
    }

    // MARK: - Version 2

    func testVersion2Opacity() throws
    {
        let scene = try read(SOGFixtures.version2)
        XCTAssertEqual(scene.colors[3], 0)
        XCTAssertEqual(scene.colors[7], 102.0 / 255, accuracy: 1e-6)
        XCTAssertEqual(scene.colors[11], 1)
        XCTAssertFalse(scene.antialiased)
    }

    func testVersion2SmallestThreeRotations() throws
    {
        let scene = try read(SOGFixtures.version2)
        func component(_ byte: Float) -> Float { (byte / 255 - 0.5) * Float(2).squareRoot() }

        // Alpha 252 leaves out w; the three kept are x, y, z.
        let small = component(128)
        assertRotation(scene, 0, [small, small, small, (1 - 3 * small * small).squareRoot()])
        // 253 leaves out x: (255, 128, 0) are w, y, z. Over unit length, so x is 0 and it's normalized.
        assertRotation(scene, 1, simd_normalize([0, small, component(0), component(255)]))
        // 255 leaves out z: (10, 200, 90) are w, x, y.
        let w = component(10), x = component(200), y = component(90)
        assertRotation(scene, 2, [x, y, (1 - w * w - x * x - y * y).squareRoot(), w])
    }

    func testVersion2Harmonics() throws
    {
        let scene = try read(SOGFixtures.version2)
        XCTAssertEqual(scene.shDegree, 1)
        for c in 0..<3
        {
            // Splat 0 uses palette entry 65, on the palette's second row; splat 1 entry 1.
            for (splat, red) in [(0, c), (1, c + 50)]
            {
                let base = (splat * 3 + c) * 3
                XCTAssertEqual(floatFromHalfBits(scene.shRest[base]), SOGFixtures.codebook(red), accuracy: 1e-3)
                XCTAssertEqual(floatFromHalfBits(scene.shRest[base + 1]), SOGFixtures.codebook(c + 100), accuracy: 1e-3)
                XCTAssertEqual(floatFromHalfBits(scene.shRest[base + 2]), SOGFixtures.codebook(255 - c), accuracy: 1e-3)
            }
        }
    }

    // MARK: - Version 3

    func testVersion3OpacityIsSquaredAndClampedToOne() throws
    {
        let scene = try read(SOGFixtures.version3)
        XCTAssertEqual(scene.colors[3], 0)
        XCTAssertEqual(scene.colors[7], 0.25, accuracy: 1e-6)
        // 255 is 1.5625: drawn as 1.
        XCTAssertEqual(scene.colors[11], 1)
        XCTAssertTrue(scene.antialiased)
    }

    func testVersion3ExponentialMapRotations() throws
    {
        let scene = try read(SOGFixtures.version3)
        assertRotation(scene, 0, [0, 0, 0, 1])
        // A full step along x is half of π: 180° about x, either way round.
        assertRotation(scene, 1, [1, 0, 0, 0])
        assertRotation(scene, 2, [-1, 0, 0, 0])
    }

    func testVersion3DropsTheFourthBand() throws
    {
        let scene = try read(SOGFixtures.version3)
        XCTAssertEqual(scene.shDegree, 3)
        XCTAssertEqual(scene.shRest.count, 3 * 15 * 3)
        // Splat 0 uses palette entry 64, at the second row's start, and splat 1 entry 1, 24 pixels
        // in: entries keep the file's 24 coefficients apart.
        XCTAssertEqual(floatFromHalfBits(scene.shRest[14 * 3]), SOGFixtures.codebook(14), accuracy: 1e-3)
        XCTAssertEqual(floatFromHalfBits(scene.shRest[(15 + 14) * 3]), SOGFixtures.codebook(64), accuracy: 1e-3)
    }

    func testNoHarmonicsIsDegreeZero() throws
    {
        let scene = try read(SOGFixtures.editingMeta(SOGFixtures.version3) { $0["shN"] = nil })
        XCTAssertEqual(scene.shDegree, 0)
        XCTAssertTrue(scene.shRest.isEmpty)
    }

    // MARK: - Files as they come

    func testReadsAFolderInsideTheArchive() throws
    {
        let files = try SOGFixtures.files(SOGFixtures.version2)
        let nested = Dictionary(uniqueKeysWithValues: files.map { ("scene/" + $0.key, $0.value) })
        XCTAssertEqual(try read(SOGFixtures.zip(nested)).positions, try read(SOGFixtures.version2).positions)
    }

    func testReadsFromAURL() throws
    {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).sog")
        try SOGFixtures.version3.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertEqual(try SplatReader.read(url: url).count, 3)
    }

    func testBadFilesThrow() throws
    {
        let v2 = SOGFixtures.version2
        let edits: [(String, (inout [String: Any]) -> Void)] = [
            ("no version", { $0["version"] = nil }),
            ("version 1", { $0["version"] = 1 }),
            ("version 4", { $0["version"] = 4 }),
            ("more splats than pixels", { $0["count"] = 5 }),
            ("negative count", { $0["count"] = -1 }),
            ("no means", { $0["means"] = nil }),
            ("short minimums", { var m = $0["means"] as! [String: Any]; m["mins"] = [0]; $0["means"] = m }),
            ("short codebook", { var m = $0["scales"] as! [String: Any]; m["codebook"] = [0]; $0["scales"] = m }),
            ("a missing file", { $0["quats"] = ["files": ["gone.webp"]] }),
            ("no files", { $0["quats"] = ["files": [String]()] }),
            ("5 SH bands", { var m = $0["shN"] as! [String: Any]; m["bands"] = 5; $0["shN"] = m }),
            ("more palette than its image", { var m = $0["shN"] as! [String: Any]; m["count"] = 1000; $0["shN"] = m }),
            ("a label past the palette", { var m = $0["shN"] as! [String: Any]; m["count"] = 2; $0["shN"] = m }),
        ]
        for (what, edit) in edits
        {
            XCTAssertThrowsError(try read(SOGFixtures.editingMeta(v2, edit)), what) { XCTAssertTrue($0 is SplatReadError, "\(what): \($0)") }
        }

        var files = try SOGFixtures.files(v2)
        files["sh0.webp"] = Data("not an image".utf8)
        XCTAssertThrowsError(try read(SOGFixtures.zip(files))) { XCTAssertTrue($0 is SplatReadError) }
        files["meta.json"] = nil
        XCTAssertThrowsError(try read(SOGFixtures.zip(files))) { XCTAssertTrue($0 is SplatReadError) }
    }

    /// Cut short or damaged anywhere, a file throws rather than crashing.
    func testDamagedArchivesNeverCrash()
    {
        for data in [SOGFixtures.version2, SOGFixtures.version3]
        {
            XCTAssertThrowsError(try read(Data()))
            for length in stride(from: 0, to: data.count, by: 7) { XCTAssertThrowsError(try read(data.prefix(length))) }

            // Damage the directory at the end, one byte at a time: some bytes don't matter.
            for i in max(0, data.count - 600)..<data.count
            {
                var damaged = data
                damaged[i] ^= 0xFF
                _ = try? read(damaged)
            }
        }
    }
}
