//
//  PointsFitTests.swift
//  Fabric
//

import XCTest
@testable import Fabric
import Metal
import Satin
import simd

/// Center & Fit on both loaders.
final class PointsFitTests: XCTestCase
{
    // MARK: - The fit itself

    func testCentersAndScalesTheLargestSideToOne()
    {
        let fit = PointsFit(positions: [10, 0, 0, 14, 2, 1], trimming: 0)
        XCTAssertEqual(fit.scale, 0.25)
        XCTAssertEqual(fit.apply([10, 0, 0]), [-0.5, -0.25, -0.125])
        XCTAssertEqual(fit.apply([14, 2, 1]), [0.5, 0.25, 0.125])
    }

    func testNothingToFitLeavesPointsAlone()
    {
        XCTAssertEqual(PointsFit(positions: [], trimming: 0), .identity)
        XCTAssertEqual(PointsFit(positions: [.nan, 0, 0], trimming: 0), .identity)
        // A single point has no size: centered only.
        let one = PointsFit(positions: [3, 4, 5], trimming: 0.01)
        XCTAssertEqual(one.scale, 1)
        XCTAssertEqual(one.apply([3, 4, 5]), [0, 0, 0])
    }

    func testTrimmingIgnoresStrays()
    {
        // 1000 points from 0 to 1 on each axis, then one a kilometer out and one that isn't a number.
        var positions = (0 ..< 1000).flatMap { i in [Float](repeating: Float(i) / 999, count: 3) }
        positions += [1000, 1000, 1000, .nan, 0, 0]
        let fit = PointsFit(positions: positions, trimming: 0.01)
        XCTAssertEqual(fit.scale, 1, accuracy: 0.05)
        XCTAssertEqual(fit.apply([0.5, 0.5, 0.5]).x, 0, accuracy: 0.02)
        // Without trimming, the stray decides.
        XCTAssertEqual(PointsFit(positions: positions, trimming: 0).scale, 0.001, accuracy: 1e-5)
    }

    func testFlippedFitMatchesFlippedPoints()
    {
        let fit = PointsFit(positions: [1, 2, 3, 5, 4, 9], trimming: 0)
        let flipped = fit.flippedYZ()
        let p = fit.apply([1, 2, 3])
        XCTAssertEqual(flipped.apply([1, -2, -3]), [p.x, -p.y, -p.z])
    }

    // MARK: - Loaded scenes

    func testCloudBoundsAreOneUnitAroundTheOrigin() throws
    {
        var cloud = PointCloud(count: 2, positions: [10, 0, 0, 14, 2, 1], colors: nil, normals: nil, intensities: nil)
        cloud.centerAndFit()
        let bounds = PointCloudPoints.bounds(of: cloud)
        XCTAssertEqual(bounds.min, [-0.5, -0.25, -0.125])
        XCTAssertEqual(bounds.max, [0.5, 0.25, 0.125])
    }

    func testSplatsShrinkWithTheirPositions()
    {
        var scene = SplatScene(count: 2, shDegree: 0)
        scene.positions = [10, 0, 0, 14, 2, 1]
        scene.scales = [0.4, 0.8, 1.2, 4, 4, 4]
        scene.centerAndFit()
        XCTAssertEqual(Array(scene.positions[0..<3]), [-0.5, -0.25, -0.125])
        XCTAssertEqual(scene.scales[0], 0.1, accuracy: 1e-6)
        XCTAssertEqual(scene.scales[2], 0.3, accuracy: 1e-6)
    }

    func testBothLoadersStartWithItOff() throws
    {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("No Metal device") }
        let context = Context(device: device, sampleCount: 1, colorPixelFormat: .bgra8Unorm, depthPixelFormat: .depth32Float)
        XCTAssertEqual(PointLoaderNode(context: context).inputCenterAndFit.value, false)
        XCTAssertEqual(GaussianSplatLoaderNode(context: context).inputCenterAndFit.value, false)
    }
}
