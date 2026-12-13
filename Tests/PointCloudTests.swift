//
//  PointCloudTests.swift
//  Fabric
//

import XCTest
import Metal
import Satin
import simd
@testable import Fabric

final class PointCloudTests: XCTestCase
{
    private let xyz: [(type: String, name: String)] = [("float", "x"), ("float", "y"), ("float", "z")]

    private func read(_ data: Data) throws -> PointCloud
    {
        try PointCloudReader.read(data: data, format: .ply)
    }

    private func assertEqual(_ a: [Float]?, _ b: [Float], accuracy: Float = 1e-6,
                             file: StaticString = #filePath, line: UInt = #line)
    {
        guard let a else { return XCTFail("nil, expected \(b)", file: file, line: line) }
        XCTAssertEqual(a.count, b.count, file: file, line: line)
        for (x, y) in zip(a, b) { XCTAssertEqual(x, y, accuracy: accuracy, file: file, line: line) }
    }

    // MARK: - PLY

    func testPLYPositionsOnly() throws
    {
        let cloud = try read(makeVertexPLY(xyz, rows: [[1, 2, 3], [4, 5, 6]]))

        XCTAssertEqual(cloud.count, 2)
        XCTAssertEqual(cloud.positions, [1, 2, 3, 4, 5, 6])
        XCTAssertNil(cloud.colors)
        XCTAssertNil(cloud.normals)
        XCTAssertNil(cloud.intensities)
    }

    func testPLYUCharColorsAndAlpha() throws
    {
        let properties = xyz + [("uchar", "red"), ("uchar", "green"), ("uchar", "blue"), ("uchar", "alpha")]
        let cloud = try read(makeVertexPLY(properties, rows: [[0, 0, 0, 255, 0, 51, 255]]))

        assertEqual(cloud.colors, [1, 0, 0.2, 1])
    }

    func testPLYUShortColors() throws
    {
        let properties = xyz + [("ushort", "red"), ("ushort", "green"), ("ushort", "blue")]
        let cloud = try read(makeVertexPLY(properties, rows: [[0, 0, 0, 65535, 0, 0]]))

        assertEqual(cloud.colors, [1, 0, 0, 1])
    }

    func testPLYFloatColorsNoAlpha() throws
    {
        let properties = xyz + [("float", "red"), ("float", "green"), ("float", "blue")]
        let cloud = try read(makeVertexPLY(properties, rows: [[0, 0, 0, 0.5, 0.25, 1]]))

        assertEqual(cloud.colors, [0.5, 0.25, 1, 1])
    }

    func testPLYDiffuseColors() throws
    {
        let properties = xyz + [("uchar", "diffuse_red"), ("uchar", "diffuse_green"), ("uchar", "diffuse_blue")]
        let cloud = try read(makeVertexPLY(properties, rows: [[0, 0, 0, 0, 255, 0]]))

        assertEqual(cloud.colors, [0, 1, 0, 1])
    }

    func testPLYGaussianFileGivesDCColorAndOpacity() throws
    {
        let cloud = try read(makePLY(count: 2, restPerChannel: 0))

        // Splat 1: f_dc = 1, opacity logit 0.
        let dc: Float = 0.5 + shC0 * 1
        assertEqual(cloud.colors, [0.5, 0.5, 0.5, 0.5, dc, dc, dc, 0.5])
        XCTAssertEqual(cloud.positions, [0, 0, 0, 1, 2, 3])
    }

    func testPLYAllZeroNormalsDropped() throws
    {
        // 3DGS files write nx ny nz as zeros: not normals anything can light.
        XCTAssertNil(try read(makePLY(count: 2, restPerChannel: 0)).normals)
    }

    func testPLYNormals() throws
    {
        let properties = xyz + [("float", "nx"), ("float", "ny"), ("float", "nz")]
        let cloud = try read(makeVertexPLY(properties, rows: [[0, 0, 0, 0, 1, 0], [0, 0, 0, 0, 0, 0]]))

        XCTAssertEqual(cloud.normals, [0, 1, 0, 0, 0, 0])
    }

    func testPLYIntensity() throws
    {
        let cloud = try read(makeVertexPLY(xyz + [("float", "intensity")], rows: [[0, 0, 0, 7.5]]))
        XCTAssertEqual(cloud.intensities, [7.5])

        let scalar = try read(makeVertexPLY(xyz + [("float", "scalar_intensity")], rows: [[0, 0, 0, 3]]))
        XCTAssertEqual(scalar.intensities, [3])
    }

    func testPLYMissingPositionThrows()
    {
        XCTAssertThrowsError(try read(makeVertexPLY([("float", "x")], rows: [[1]])))
        {
            XCTAssertEqual($0 as? SplatReadError, .missingProperty("x/y/z"))
        }
    }

    // MARK: - Orientation

    func testReorientZUp()
    {
        var cloud = PointCloud(count: 1, positions: [1, 2, 3], colors: nil, normals: [0, 0, 1], intensities: nil)
        cloud.reorient(.zUp)

        XCTAssertEqual(cloud.positions, [1, 3, -2])
        XCTAssertEqual(cloud.normals, [0, 1, 0])
    }

    func testReorientFlipYZ()
    {
        var cloud = PointCloud(count: 1, positions: [1, 2, 3], colors: nil, normals: [0, 1, 0], intensities: nil)
        cloud.reorient(.flipYZ)

        XCTAssertEqual(cloud.positions, [1, -2, -3])
        XCTAssertEqual(cloud.normals, [0, -1, 0])
    }

    func testReorientAsStoredKeepsPositions()
    {
        var cloud = PointCloud(count: 1, positions: [1, 2, 3], colors: nil, normals: nil, intensities: nil)
        cloud.reorient(.asStored)

        XCTAssertEqual(cloud.positions, [1, 2, 3])
    }

    // MARK: - Format

    func testFormatFromUppercaseExtension()
    {
        XCTAssertEqual(PointCloudFormat(url: URL(fileURLWithPath: "/a/B.PLY")), .ply)
        XCTAssertEqual(PointCloudFormat(url: URL(fileURLWithPath: "/a/b.Pcd")), .pcd)
        XCTAssertNil(PointCloudFormat(url: URL(fileURLWithPath: "/a/b.splat")))
    }

    // MARK: - Publishing

    private func device() throws -> MTLDevice
    {
        try XCTUnwrap(MTLCreateSystemDefaultDevice())
    }

    func testPublishAttributesAndBounds() throws
    {
        let cloud = PointCloud(count: 2, positions: [1, -2, 3, -4, 5, 0.5], colors: [1, 0, 0, 1, 0, 1, 0, 1],
                               normals: nil, intensities: nil)
        let points = try XCTUnwrap(try PointCloudPoints.publish(cloud, device: device()))

        XCTAssertEqual(points.count, 2)
        XCTAssertNotNil(points.attribute(.position))
        XCTAssertNotNil(points.attribute(.color))
        XCTAssertNil(points.attribute(.normal))
        let bounds = try XCTUnwrap(points.bounds)
        XCTAssertEqual(bounds.min, simd_float3(-4, -2, 0.5))
        XCTAssertEqual(bounds.max, simd_float3(1, 5, 3))
    }

    func testPublishCarriesNormalsAndIntensity() throws
    {
        let cloud = PointCloud(count: 1, positions: [0, 0, 0], colors: nil, normals: [0, 1, 0], intensities: [9])
        let points = try XCTUnwrap(try PointCloudPoints.publish(cloud, device: device()))

        XCTAssertNotNil(points.attribute(.normal))
        let intensity = try XCTUnwrap(points.attribute(.custom("intensity")))
        XCTAssertEqual(intensity.layout.components, 1)
        XCTAssertEqual(intensity.layout.scalar, .float32)
    }

    func testPublishWithoutColorHasNoColorAttribute() throws
    {
        let cloud = PointCloud(count: 1, positions: [0, 0, 0], colors: nil, normals: nil, intensities: nil)
        let points = try XCTUnwrap(try PointCloudPoints.publish(cloud, device: device()))

        XCTAssertNil(points.attribute(.color))
    }

    func testPublishEmptyIsNil() throws
    {
        let cloud = PointCloud(count: 0, positions: [], colors: nil, normals: nil, intensities: nil)
        XCTAssertNil(try PointCloudPoints.publish(cloud, device: device()))
    }
}
