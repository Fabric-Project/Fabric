//
//  PointCloudPoints.swift
//  Fabric
//

import Foundation
import Metal
import Satin
import simd

/// How a point cloud is laid out as Points, by attribute name.
///
/// | name | layout |
/// |---|---|
/// | position | float32 × 3 |
/// | color | optional, float32 × 4: rgb, alpha |
/// | normal | optional, float32 × 3 |
/// | intensity | optional, custom, float32 × 1, as the file gave it |
///
/// Only what the file had is published: with no color, a material draws its own. Bounds are the
/// box around the positions, so a mesh of these Points culls and frames like any other.
enum PointCloudPoints
{
    static let intensityKey = AttributeName.custom("intensity")

    /// `cloud` as Points in new shared buffers on `device`; nil when it has no points.
    static func publish(_ cloud: PointCloud, device: MTLDevice) throws -> Satin.Points?
    {
        let count = cloud.count
        guard count > 0 else { return nil }

        func attribute(_ values: [Float], components: Int, label: String) throws -> PublishedAttribute
        {
            try PointsPublishing.attribute(values, scalar: .float32, components: components, count: count, label: label, device: device)
        }

        var attributes: [(AttributeName, PublishedAttribute)] = [
            (.position, try attribute(cloud.positions, components: 3, label: "Point Positions")),
        ]
        if let colors = cloud.colors { attributes.append((.color, try attribute(colors, components: 4, label: "Point Colors"))) }
        if let normals = cloud.normals { attributes.append((.normal, try attribute(normals, components: 3, label: "Point Normals"))) }
        if let intensities = cloud.intensities
        {
            attributes.append((intensityKey, try attribute(intensities, components: 1, label: "Point Intensities")))
        }

        return try Satin.Points(attributes: attributes, bounds: bounds(of: cloud))
    }

    static func bounds(of cloud: PointCloud) -> Bounds
    {
        cloud.positions.withUnsafeBufferPointer { values in
            Bounds(containing: (0..<cloud.count).lazy.map { i in
                simd_float3(values[i * 3], values[i * 3 + 1], values[i * 3 + 2])
            })
        }
    }
}
