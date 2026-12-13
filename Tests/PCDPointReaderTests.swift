//
//  PCDPointReaderTests.swift
//  Fabric
//

import XCTest
@testable import Fabric

final class PCDPointReaderTests: XCTestCase
{
    private func header(fields: [(name: String, size: Int, type: String)], width: Int, height: Int = 1,
                        points: Int? = nil, data: String) -> String
    {
        """
        # .PCD v0.7 - Point Cloud Data file format
        VERSION 0.7
        FIELDS \(fields.map(\.name).joined(separator: " "))
        SIZE \(fields.map { String($0.size) }.joined(separator: " "))
        TYPE \(fields.map(\.type).joined(separator: " "))
        COUNT \(fields.map { _ in "1" }.joined(separator: " "))
        WIDTH \(width)
        HEIGHT \(height)
        VIEWPOINT 0 0 0 1 0 0 0
        POINTS \(points ?? width * height)
        DATA \(data)

        """
    }

    private let xyzFields: [(name: String, size: Int, type: String)] = [("x", 4, "F"), ("y", 4, "F"), ("z", 4, "F")]

    private func bytes<T>(_ value: T) -> [UInt8]
    {
        withUnsafeBytes(of: value) { Array($0) }
    }

    private func read(_ data: Data) throws -> PointCloud
    {
        try PointCloudReader.read(data: data, format: .pcd)
    }

    /// LZF made of literal runs only: a valid stream any decoder must take.
    private func lzfLiterals(_ input: [UInt8]) -> [UInt8]
    {
        var out: [UInt8] = []
        var index = 0
        while index < input.count
        {
            let run = min(32, input.count - index)
            out.append(UInt8(run - 1))
            out += input[index..<(index + run)]
            index += run
        }
        return out
    }

    // MARK: - LZF

    func testLZFBackReference() throws
    {
        let input: [UInt8] = [0x02, 0x61, 0x62, 0x63, 0xE0, 0x00, 0x02]
        var output = [UInt8](repeating: 0, count: 12)
        let written = try input.withUnsafeBytes { inBytes in
            try output.withUnsafeMutableBytes { try LZF.decompress(inBytes, into: $0) }
        }
        XCTAssertEqual(written, 12)
        XCTAssertEqual(String(decoding: output, as: UTF8.self), "abcabcabcabc")
    }

    func testLZFCorruptThrows()
    {
        // A back-reference before the start of the output.
        let input: [UInt8] = [0x20, 0x05]
        var output = [UInt8](repeating: 0, count: 8)
        XCTAssertThrowsError(try input.withUnsafeBytes { inBytes in
            try output.withUnsafeMutableBytes { try LZF.decompress(inBytes, into: $0) }
        })
    }

    func testLZFOverrunThrows()
    {
        // A literal run longer than the output.
        let input: [UInt8] = [0x03, 1, 2, 3, 4]
        var output = [UInt8](repeating: 0, count: 2)
        XCTAssertThrowsError(try input.withUnsafeBytes { inBytes in
            try output.withUnsafeMutableBytes { try LZF.decompress(inBytes, into: $0) }
        })
    }

    // MARK: - PCD

    func testASCII() throws
    {
        let red = Float(bitPattern: 0x00FF_0000)
        let text = header(fields: xyzFields + [("rgb", 4, "F")], width: 2, data: "ascii")
            + "1 2 3 \(red)\n4 5 6 \(Float(bitPattern: 0x0000_00FF))\n"
        let cloud = try read(Data(text.utf8))

        XCTAssertEqual(cloud.count, 2)
        XCTAssertEqual(cloud.positions, [1, 2, 3, 4, 5, 6])
        XCTAssertEqual(cloud.colors, [1, 0, 0, 1, 0, 0, 1, 1])
    }

    func testASCIIIntegerRGBA() throws
    {
        // 0x80FF0000: half-opaque red, as a uint32.
        let text = header(fields: xyzFields + [("rgba", 4, "U")], width: 1, data: "ascii") + "0 0 0 \(UInt32(0x80FF_0000))\n"
        let colors = try XCTUnwrap(read(Data(text.utf8)).colors)

        XCTAssertEqual(colors[0], 1)
        XCTAssertEqual(colors[1], 0)
        XCTAssertEqual(colors[3], Float(0x80) / 255, accuracy: 1e-6)
    }

    func testBinary() throws
    {
        var data = Data(header(fields: xyzFields + [("intensity", 4, "F")], width: 2, data: "binary").utf8)
        for row: [Float] in [[1, 2, 3, 0.5], [4, 5, 6, 1]] { for value in row { data.append(contentsOf: bytes(value)) } }
        let cloud = try read(data)

        XCTAssertEqual(cloud.positions, [1, 2, 3, 4, 5, 6])
        XCTAssertEqual(cloud.intensities, [0.5, 1])
        XCTAssertNil(cloud.colors)
    }

    func testBinaryNormals() throws
    {
        let fields = xyzFields + [("normal_x", 4, "F"), ("normal_y", 4, "F"), ("normal_z", 4, "F")]
        var data = Data(header(fields: fields, width: 1, data: "binary").utf8)
        for value: Float in [0, 0, 0, 0, 1, 0] { data.append(contentsOf: bytes(value)) }

        XCTAssertEqual(try read(data).normals, [0, 1, 0])
    }

    func testBinaryCompressed() throws
    {
        // Field-major: every x, then every y, then every z.
        let xs: [Float] = [1, 4, 7], ys: [Float] = [2, 5, 8], zs: [Float] = [3, 6, 9]
        var payload: [UInt8] = []
        for column in [xs, ys, zs] { for value in column { payload += bytes(value) } }
        let compressed = lzfLiterals(payload)

        var data = Data(header(fields: xyzFields, width: 3, data: "binary_compressed").utf8)
        data.append(contentsOf: bytes(UInt32(compressed.count).littleEndian))
        data.append(contentsOf: bytes(UInt32(payload.count).littleEndian))
        data.append(contentsOf: compressed)

        XCTAssertEqual(try read(data).positions, [1, 2, 3, 4, 5, 6, 7, 8, 9])
    }

    func testOrganizedNaNPointsDropped() throws
    {
        var data = Data(header(fields: xyzFields, width: 2, height: 2, data: "binary").utf8)
        for row: [Float] in [[1, 1, 1], [.nan, .nan, .nan], [2, 2, 2], [3, .nan, 3]]
        {
            for value in row { data.append(contentsOf: bytes(value)) }
        }
        let cloud = try read(data)

        XCTAssertEqual(cloud.count, 2)
        XCTAssertEqual(cloud.positions, [1, 1, 1, 2, 2, 2])
    }

    func testUnknownFieldsSkipped() throws
    {
        let fields = xyzFields + [("label", 4, "U"), ("rgb", 4, "F")]
        var data = Data(header(fields: fields, width: 1, data: "binary").utf8)
        for value: Float in [1, 2, 3] { data.append(contentsOf: bytes(value)) }
        data.append(contentsOf: bytes(UInt32(7)))
        data.append(contentsOf: bytes(UInt32(0x0000_FF00)))

        let cloud = try read(data)
        XCTAssertEqual(cloud.positions, [1, 2, 3])
        XCTAssertEqual(cloud.colors, [0, 1, 0, 1])
    }

    func testTruncatedBinaryThrows()
    {
        var data = Data(header(fields: xyzFields, width: 2, data: "binary").utf8)
        for value: Float in [1, 2, 3, 4] { data.append(contentsOf: bytes(value)) }
        XCTAssertThrowsError(try read(data))
        {
            XCTAssertEqual($0 as? SplatReadError, .unexpectedEndOfFile)
        }
    }

    func testMissingXYZThrows()
    {
        let text = header(fields: [("x", 4, "F")], width: 1, data: "ascii") + "1\n"
        XCTAssertThrowsError(try read(Data(text.utf8)))
        {
            XCTAssertEqual($0 as? SplatReadError, .missingProperty("x/y/z"))
        }
    }

    // MARK: - Review fixes

    func testBinaryOpaqueRGBKeepsExactBits() throws
    {
        // PCL's default alpha 255 makes these float bits a NaN; they must not be touched.
        var data = Data(header(fields: xyzFields + [("rgb", 4, "F")], width: 1, data: "binary").utf8)
        for value: Float in [0, 0, 0] { data.append(contentsOf: bytes(value)) }
        data.append(contentsOf: bytes(UInt32(0xFF88_1020).littleEndian))

        let colors = try XCTUnwrap(read(data).colors)
        XCTAssertEqual(colors[0], Float(0x88) / 255, accuracy: 1e-6)
        XCTAssertEqual(colors[1], Float(0x10) / 255, accuracy: 1e-6)
        XCTAssertEqual(colors[2], Float(0x20) / 255, accuracy: 1e-6)
        XCTAssertEqual(colors[3], 1)
    }

    func testCompressedOpaqueRGBKeepsExactBits() throws
    {
        var payload: [UInt8] = []
        for value: Float in [0, 0, 0] { payload += bytes(value) }
        payload += bytes(UInt32(0xFF88_1020).littleEndian)
        let compressed = lzfLiterals(payload)
        var data = Data(header(fields: xyzFields + [("rgb", 4, "F")], width: 1, data: "binary_compressed").utf8)
        data.append(contentsOf: bytes(UInt32(compressed.count).littleEndian))
        data.append(contentsOf: bytes(UInt32(payload.count).littleEndian))
        data.append(contentsOf: compressed)

        XCTAssertEqual(try XCTUnwrap(read(data).colors)[0], Float(0x88) / 255, accuracy: 1e-6)
    }

    func testASCIIRGBWrittenAsInteger() throws
    {
        // PCL ≥ 1.8 writes an F rgb field in ASCII as the uint32 of its bits.
        let text = header(fields: xyzFields + [("rgb", 4, "F")], width: 2, data: "ascii")
            + "0 0 0 4294901760\n0 0 0 16711680\n"
        XCTAssertEqual(try read(Data(text.utf8)).colors, [1, 0, 0, 1, 1, 0, 0, 1])
    }

    func testASCIIHugePointCountThrows()
    {
        let text = header(fields: xyzFields, width: 1, points: Int.max, data: "ascii") + "1 2 3\n"
        XCTAssertThrowsError(try read(Data(text.utf8)))
    }

    func testCountZeroThrows()
    {
        var text = header(fields: xyzFields, width: 1, points: 1_000_000, data: "binary")
        text = text.replacingOccurrences(of: "COUNT 1 1 1", with: "COUNT 0 0 0")
        XCTAssertThrowsError(try read(Data(text.utf8)))
    }
}
