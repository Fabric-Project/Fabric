//
//  XYZPointReaderTests.swift
//  Fabric
//

import XCTest
@testable import Fabric

final class XYZPointReaderTests: XCTestCase
{
    private func read(_ text: String, pts: Bool = false) throws -> PointCloud
    {
        try PointCloudReader.read(data: Data(text.utf8), format: pts ? .pts : .xyz)
    }

    private func assertEqual(_ a: [Float]?, _ b: [Float], file: StaticString = #filePath, line: UInt = #line)
    {
        guard let a else { return XCTFail("nil, expected \(b)", file: file, line: line) }
        XCTAssertEqual(a.count, b.count, file: file, line: line)
        for (x, y) in zip(a, b) { XCTAssertEqual(x, y, accuracy: 1e-6, file: file, line: line) }
    }

    func testThreeColumnsArePositions() throws
    {
        let cloud = try read("1 2 3\n4 5 6\n")

        XCTAssertEqual(cloud.count, 2)
        XCTAssertEqual(cloud.positions, [1, 2, 3, 4, 5, 6])
        XCTAssertNil(cloud.colors)
        XCTAssertNil(cloud.normals)
        XCTAssertNil(cloud.intensities)
    }

    func testFourColumnsAddIntensity() throws
    {
        let cloud = try read("1 2 3 -120\n")
        XCTAssertEqual(cloud.intensities, [-120])
    }

    func testSixColumnsRGB255() throws
    {
        let cloud = try read("1 2 3 255 128 0\n")
        assertEqual(cloud.colors, [1, Float(128) / 255, 0, 1])
        XCTAssertNil(cloud.normals)
    }

    func testSixColumnsRGBUnit() throws
    {
        let cloud = try read("1 2 3 0.5 0.25 0\n4 5 6 0.1 0.1 0.1\n")
        assertEqual(cloud.colors, [0.5, 0.25, 0, 1, 0.1, 0.1, 0.1, 1])
    }

    func testSixColumnsNormals() throws
    {
        let cloud = try read("0 0 0 0 0 1\n1 1 1 0.6 0.8 0\n")
        XCTAssertEqual(cloud.normals, [0, 0, 1, 0.6, 0.8, 0])
        XCTAssertNil(cloud.colors)
    }

    func testSevenColumnsArePTSIntensityAndRGB() throws
    {
        let cloud = try read("1 2 3 -5 255 0 0\n")
        XCTAssertEqual(cloud.intensities, [-5])
        assertEqual(cloud.colors, [1, 0, 0, 1])
    }

    func testNineColumnsAreRGBAndNormals() throws
    {
        let cloud = try read("1 2 3 0 255 0 0 1 0\n")
        assertEqual(cloud.colors, [0, 1, 0, 1])
        XCTAssertEqual(cloud.normals, [0, 1, 0])
    }

    func testOtherColumnCountsKeepPositions() throws
    {
        let cloud = try read("1 2 3 9 9\n")
        XCTAssertEqual(cloud.positions, [1, 2, 3])
        XCTAssertNil(cloud.colors)
        XCTAssertNil(cloud.intensities)
    }

    func testHeaderAndCommentsSkipped() throws
    {
        let cloud = try read("X,Y,Z\n# note\n// another\n\n1,2,3\r\n4,5,6\n")
        XCTAssertEqual(cloud.count, 2)
        XCTAssertEqual(cloud.positions, [1, 2, 3, 4, 5, 6])
    }

    func testTabsSeparate() throws
    {
        XCTAssertEqual(try read("1\t2\t3\n").positions, [1, 2, 3])
    }

    func testPTSCountLineSkipped() throws
    {
        let cloud = try read("2\n1 2 3 0 255 0 0\n4 5 6 0 0 0 255\n", pts: true)
        XCTAssertEqual(cloud.count, 2)
        XCTAssertEqual(cloud.intensities, [0, 0])
        assertEqual(cloud.colors, [1, 0, 0, 1, 0, 0, 1, 1])
    }

    func testShortRowThrows()
    {
        XCTAssertThrowsError(try read("1 2 3 255 0 0\n4 5 6\n"))
        {
            XCTAssertEqual($0 as? SplatReadError, .malformedRow(2))
        }
    }

    func testEmptyFile() throws
    {
        XCTAssertEqual(try read("").count, 0)
        XCTAssertEqual(try read("# only a comment\n").count, 0)
    }

    func testLargeFileReadsQuickly() throws
    {
#if DEBUG
        throw XCTSkip("Timed in optimized builds only")
#else
        var text = ""
        text.reserveCapacity(1_000_000 * 24)
        for i in 0..<1_000_000 { text += "\(Float(i) * 0.001) \(Float(i) * 0.002) \(Float(i) * 0.003)\n" }
        let data = Data(text.utf8)

        let start = Date()
        let cloud = try PointCloudReader.read(data: data, format: .xyz)
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertEqual(cloud.count, 1_000_000)
        XCTAssertLessThan(elapsed, 2)
#endif
    }
}
