//
//  PointLoaderNodeTests.swift
//  Fabric
//

import XCTest
import Metal
import UniformTypeIdentifiers
@testable import Fabric

final class PointLoaderNodeTests: XCTestCase
{
    private func temporaryFile(_ name: String, _ contents: String) throws -> URL
    {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent(name)
        try Data(contents.utf8).write(to: url)
        return url
    }

    func testSupportedContentTypes()
    {
        let extensions = Set(PointLoaderNode.supportedContentTypes.flatMap { $0.tags[.filenameExtension] ?? [] })
        for ext in ["ply", "pcd", "xyz", "pts"] { XCTAssertTrue(extensions.contains(ext), "missing .\(ext)") }
    }

    func testLoadReorients() throws
    {
        let url = try temporaryFile("cloud.xyz", "1 2 3\n")
        let cloud = try PointLoaderNode.load(url: url, orientation: .zUp)

        XCTAssertEqual(cloud.positions, [1, 3, -2])
    }

    func testLoadMissingFileThrowsNotFound()
    {
        let url = URL(fileURLWithPath: "/nonexistent/\(UUID().uuidString).ply")
        XCTAssertThrowsError(try PointLoaderNode.load(url: url, orientation: .asStored))
        {
            guard case SplatLoadError.notFound(url)? = $0 as? SplatLoadError else { return XCTFail("\($0)") }
        }
    }

    func testEmptyCloudPublishesNothingWithWarning() throws
    {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let empty = PointCloud(count: 0, positions: [], colors: nil, normals: nil, intensities: nil)
        let result = try PointLoaderNode.publishable(empty, device: device)

        XCTAssertNil(result.points)
        XCTAssertEqual(result.count, 0)
        XCTAssertEqual(result.status, .warning("The file has no points"))
    }

    func testCloudPublishesPointsAndCount() throws
    {
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let cloud = PointCloud(count: 2, positions: [0, 0, 0, 1, 1, 1], colors: nil, normals: nil, intensities: nil)
        let result = try PointLoaderNode.publishable(cloud, device: device)

        XCTAssertEqual(result.points?.count, 2)
        XCTAssertEqual(result.count, 2)
        XCTAssertNil(result.status)
    }

    /// The sample clouds in Fabric-Samples/Assets/Point Clouds: a torus, the same in every format.
    func testSampleCloudsRead() throws
    {
        let samples = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fabric-Samples/Assets/Point Clouds")
        guard FileManager.default.fileExists(atPath: samples.path) else { throw XCTSkip("Fabric-Samples is not checked out") }
        for (name, orientation) in [("torus.ply", PointOrientation.asStored), ("torus.pcd", .zUp), ("torus.xyz", .asStored)]
        {
            let cloud = try PointLoaderNode.load(url: samples.appendingPathComponent(name), orientation: orientation)
            XCTAssertEqual(cloud.count, 4096, name)
            XCTAssertNotNil(cloud.colors, name)
            XCTAssertNotNil(cloud.normals, name)
            // Y-up once loaded: the torus lies in the XZ plane, 0.25 thick.
            let ys = stride(from: 1, to: cloud.positions.count, by: 3).map { cloud.positions[$0] }
            XCTAssertLessThanOrEqual(ys.map(abs).max() ?? 1, 0.2501, name)
        }
    }
}
