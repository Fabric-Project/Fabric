//
//  SplatPoints.swift
//  Fabric
//

import Foundation
import Metal
import Satin
import simd

/// How a splat scene is laid out as Points, by attribute name: what the Gaussian Splat Material reads.
///
/// | name | layout |
/// |---|---|
/// | position | float32 × 3, packed (12 bytes) |
/// | color | float32 × 4: view-independent rgb, linear opacity |
/// | scale | float32 × 3, linear |
/// | rotation | float32 × 4, unit quaternion x y z w |
/// | sh | optional: one record per splat, float16 RGB per SH coefficient beyond DC (3, 8 or 15) |
/// | order | optional uint32: draw order, attached by Splat Geometry from Points Sort's Order |
///
/// Attributes are found by name, so they can be declared in any order, and SH travels with its
/// splats through anything that keeps the Points whole. Any material can draw these Points too:
/// position and color are standard.
enum SplatPoints
{
    static let scaleKey = AttributeName.scale
    static let rotationKey = AttributeName.rotation
    static let shKey = AttributeName.sh
    static let orderKey = AttributeName.custom("order")

    /// Publishes `scene` as Points in new shared buffers on `device` (see `PointsPublishing`).
    static func publish(_ scene: SplatScene, device: MTLDevice) throws -> Satin.Points
    {
        let count = scene.count

        func attribute(_ values: [Float], components: Int, label: String) throws -> PublishedAttribute
        {
            try PointsPublishing.attribute(values, scalar: .float32, components: components, count: count, label: label, device: device)
        }

        var attributes: [(AttributeName, PublishedAttribute)] = [
            (.position, try attribute(scene.positions, components: 3, label: "Splat Positions")),
            (.color, try attribute(scene.colors, components: 4, label: "Splat Colors")),
            (scaleKey, try attribute(scene.scales, components: 3, label: "Splat Scales")),
            (rotationKey, try attribute(scene.rotations, components: 4, label: "Splat Rotations")),
        ]
        let coefficients = scene.shCoefficients
        if coefficients > 0, count > 0
        {
            let buffer = scene.shRest.withUnsafeBytes {
                device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared)
            }
            guard let buffer else { throw SplatPublishError.outOfMemory("Splat SH") }
            buffer.label = "Splat SH"
            attributes.append((shKey, shAttribute(buffer, coefficients: coefficients, count: count)))
        }
        return try Satin.Points(attributes: attributes, bounds: bounds(of: scene))
    }

    /// `buffer`'s SH as the `sh` attribute: `count` records of `coefficients` float16 RGB triples,
    /// packed splat after splat, as `SplatScene.shRest` and the timelines lay them out.
    static func shAttribute(_ buffer: MTLBuffer, coefficients: Int, count: Int) -> PublishedAttribute
    {
        PublishedAttribute(adopting: buffer,
                           layout: AttributeLayout(scalar: .float16, components: coefficients * 3, byteOffset: 0, byteStride: coefficients * 6),
                           count: count)
    }

    /// Nil, unknown, so the mesh is never culled. Bounds around the centers would cull a mesh whose
    /// splats reach into view from outside it, and their reach depends on the material's Splat
    /// Scale, which the Points can't know. The vertex stage culls each splat by its extent instead.
    static func bounds(of scene: SplatScene) -> Bounds?
    {
        nil
    }
}

enum SplatPublishError: Error, CustomStringConvertible
{
    case outOfMemory(String)

    var description: String
    {
        switch self
        {
        case .outOfMemory(let label): return "Could not allocate \(label)"
        }
    }
}
