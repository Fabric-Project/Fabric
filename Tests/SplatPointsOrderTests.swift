//
//  SplatPointsOrderTests.swift
//  Fabric
//

import XCTest
@testable import Fabric
import Metal
import Satin
import simd

final class SplatPointsOrderTests: XCTestCase
{
    // MARK: - Order attribute

    func testOrderIsAddedByNameAndEverythingElseCarriesOver() throws
    {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("No Metal device") }
        var scene = SplatScene(count: 2, shDegree: 1)
        scene.rotations = [0, 0, 0, 1, 0, 0, 0, 1]
        let points = try SplatPoints.publish(scene, device: device)

        let buffer = device.makeBuffer(length: 8, options: .storageModeShared)!
        let order = PublishedAttribute(adopting: buffer,
                                       layout: AttributeLayout(scalar: .uint32, components: 1, byteOffset: 0, byteStride: 4),
                                       count: 2)
        let sorted = try SplatGeometryNode.points(points, withOrder: order)
        XCTAssertTrue(sorted.attribute(SplatPoints.orderKey) === order)
        for key in [AttributeName.position, .color, SplatPoints.scaleKey, SplatPoints.rotationKey, SplatPoints.shKey]
        {
            XCTAssertTrue(sorted.attribute(key) === points.attribute(key), "\(key) carries over")
        }

        // Sorting again replaces the order rather than adding one.
        let again = try SplatGeometryNode.points(sorted, withOrder: order)
        XCTAssertEqual(again.attributes.count, sorted.attributes.count)
    }

    func testSHIsOneRecordPerSplatInsideThePoints() throws
    {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("No Metal device") }
        let points = try SplatPoints.publish(SplatScene(count: 5, shDegree: 2), device: device)
        let sh = try XCTUnwrap(points.attribute(SplatPoints.shKey))
        XCTAssertEqual(sh.count, 5)
        XCTAssertEqual(sh.layout.scalar, .float16)
        XCTAssertEqual(sh.layout.components, 8 * 3)
        XCTAssertEqual(sh.layout.byteStride, 8 * 6)
        XCTAssertTrue(sh.isPulled, "wider than a vertex format: shaders read it from its buffer")

        let flat = try SplatPoints.publish(SplatScene(count: 5, shDegree: 0), device: device)
        XCTAssertNil(flat.attribute(SplatPoints.shKey))
    }
}
