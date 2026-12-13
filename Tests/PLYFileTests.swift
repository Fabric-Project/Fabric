//
//  PLYFileTests.swift
//  Fabric
//

import XCTest
@testable import Fabric

final class PLYFileTests: XCTestCase
{
    /// Reads every vertex's named properties into rows.
    private func rows(_ file: PLYFile, _ names: [String]) throws -> [[Float]]
    {
        let properties = names.map { file.properties[$0]! }
        var rows: [[Float]] = []
        try file.forEachVertex { _, record in rows.append(properties.map { record($0) }) }
        return rows
    }

    private func binaryXYZ(_ points: [SIMD3<Float>], bigEndian: Bool, trailer: String = "", trailerBytes: [UInt8] = []) -> Data
    {
        let format = bigEndian ? "binary_big_endian" : "binary_little_endian"
        var data = Data("ply\nformat \(format) 1.0\nelement vertex \(points.count)\nproperty float x\nproperty float y\nproperty float z\n\(trailer)end_header\n".utf8)
        for point in points
        {
            for value in [point.x, point.y, point.z]
            {
                let bits = bigEndian ? value.bitPattern.bigEndian : value.bitPattern.littleEndian
                withUnsafeBytes(of: bits) { data.append(contentsOf: $0) }
            }
        }
        data.append(contentsOf: trailerBytes)
        return data
    }

    func testASCIIVertices() throws
    {
        let text = """
        ply
        format ascii 1.0
        element vertex 2
        property float x
        property float y
        property float z
        property uchar red
        property uchar green
        property uchar blue
        end_header
        1 2 3 255 0 0
        4 5 6 0 255 0

        """
        let file = try PLYFile(data: Data(text.utf8))

        XCTAssertEqual(file.format, .ascii)
        XCTAssertEqual(file.vertexCount, 2)
        XCTAssertEqual(try rows(file, ["x", "y", "z", "red", "green", "blue"]),
                       [[1, 2, 3, 255, 0, 0], [4, 5, 6, 0, 255, 0]])
    }

    func testBigEndianMatchesLittleEndian() throws
    {
        let points: [SIMD3<Float>] = [[1, 2, 3], [-4.5, 0.25, 1e6], [0, -0, 7]]
        let little = try PLYFile(data: binaryXYZ(points, bigEndian: false))
        let big = try PLYFile(data: binaryXYZ(points, bigEndian: true))

        XCTAssertEqual(big.format, .binaryBigEndian)
        XCTAssertEqual(try rows(big, ["x", "y", "z"]), try rows(little, ["x", "y", "z"]))
        XCTAssertEqual(try rows(big, ["x", "y", "z"])[1], [-4.5, 0.25, 1e6])
    }

    func testFacesAfterVerticesAreIgnored() throws
    {
        // One triangle: count 3, then indices 0 1 2 as int32.
        var face: [UInt8] = [3]
        for index: Int32 in [0, 1, 2] { withUnsafeBytes(of: index.littleEndian) { face += $0 } }
        let data = binaryXYZ([[0, 0, 0], [1, 0, 0], [0, 1, 0]], bigEndian: false,
                             trailer: "element face 1\nproperty list uchar int vertex_indices\n", trailerBytes: face)
        let file = try PLYFile(data: data)

        XCTAssertEqual(file.vertexCount, 3)
        XCTAssertEqual(try rows(file, ["x", "y"]), [[0, 0], [1, 0], [0, 1]])
    }

    func testListBeforeVerticesThrows()
    {
        let text = "ply\nformat binary_little_endian 1.0\nelement face 1\nproperty list uchar int vertex_indices\nelement vertex 1\nproperty float x\nend_header\n"
        XCTAssertThrowsError(try PLYFile(data: Data(text.utf8)).forEachVertex { _, _ in })
        {
            guard case SplatReadError.unsupportedFormat = $0 else { return XCTFail("\($0)") }
        }
    }

    func testTruncatedBinaryThrows()
    {
        var data = binaryXYZ([[1, 2, 3], [4, 5, 6]], bigEndian: false)
        data.removeLast(4)
        XCTAssertThrowsError(try PLYFile(data: data).forEachVertex { _, _ in })
        {
            XCTAssertEqual($0 as? SplatReadError, .unexpectedEndOfFile)
        }
    }

    func testTruncatedASCIIThrows()
    {
        let text = "ply\nformat ascii 1.0\nelement vertex 2\nproperty float x\nend_header\n1\n"
        XCTAssertThrowsError(try PLYFile(data: Data(text.utf8)).forEachVertex { _, _ in })
        {
            XCTAssertEqual($0 as? SplatReadError, .unexpectedEndOfFile)
        }
    }

    func testASCIISkipsElementsBeforeVertices() throws
    {
        let text = "ply\nformat ascii 1.0\nelement camera 1\nproperty float fov\nelement vertex 1\nproperty float x\nend_header\n60\n9\n"
        XCTAssertEqual(try rows(PLYFile(data: Data(text.utf8)), ["x"]), [[9]])
    }

    func testASCIIHugeVertexCountThrows()
    {
        let text = "ply\nformat ascii 1.0\nelement vertex 9223372036854775807\nproperty float x\nproperty float y\nproperty float z\nend_header\n1 2 3\n"
        XCTAssertThrowsError(try PLYFile(data: Data(text.utf8)))
        {
            XCTAssertEqual($0 as? SplatReadError, .unexpectedEndOfFile)
        }
        // And through both readers, which allocate by the count.
        XCTAssertThrowsError(try PointCloudReader.read(data: Data(text.utf8), format: .ply))
        XCTAssertThrowsError(try SplatReader.read(data: Data(text.utf8), format: .ply))
    }
}
