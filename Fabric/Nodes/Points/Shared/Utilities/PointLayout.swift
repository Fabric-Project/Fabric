//
//  PointLayout.swift
//  Fabric
//

import Foundation
import Satin
import simd

#if SWIFT_PACKAGE
import SatinCore
#endif

/// Where Line, Ring and Grid layouts place their points, on the CPU: the one
/// copy of the math behind the array nodes (Line Points, Ring Points, Grid
/// Points) and the Points nodes (Points Line, Points Ring, Points Grid).
///
/// Each layout lies in a canonical local frame that `orientation` rotates into
/// world space: a line along local +X, a ring and a grid in local XY with +Z
/// their normal. The identity orientation leaves the frame as it is.
enum PointLayout
{
    /// The local +Z axis in world space: the normal of a ring or a grid, and
    /// the way a line's points face.
    static func normal(orientation: simd_quatf) -> simd_float3
    {
        matrix_float3x3(orientation).columns.2
    }

    /// Publishes `positions` as points written on the CPU, each facing
    /// `normal`, so Points to Line Geometry's CPU tessellator can read them
    /// too. `strokeStarts`, one per point, breaks the points into strokes; nil
    /// leaves them one stroke. Nil when there are no positions.
    static func points(positions: ContiguousArray<simd_float3>,
                       normal: simd_float3,
                       strokeStarts: ContiguousArray<UInt8>?,
                       allocator: GPUAllocator,
                       label: String) throws -> Satin.Points?
    {
        guard let first = positions.first else { return nil }

        var minimum = first
        var maximum = first
        for position in positions
        {
            minimum = simd_min(minimum, position)
            maximum = simd_max(maximum, position)
        }

        let normals = ContiguousArray(repeating: normal, count: positions.count)

        var attributes: [(AttributeName, PublishedAttribute)] = [
            (.position, try PublishedAttribute.publishing(positions, scalar: .float32, components: 3, allocator: allocator, label: "\(label) Positions")),
            (.normal, try PublishedAttribute.publishing(normals, scalar: .float32, components: 3, allocator: allocator, label: "\(label) Normals")),
        ]
        if let strokeStarts
        {
            attributes.append((.strokeStart, try PublishedAttribute.publishing(strokeStarts, scalar: .uint8, components: 1, allocator: allocator, label: "\(label) Stroke Starts")))
        }

        return try Satin.Points(attributes: attributes, bounds: .known(Bounds(min: minimum, max: maximum)))
    }

    /// `count` points along a line of length `spread`, endpoint-inclusive: the
    /// first and last sit at either end. A single point sits at the centre.
    static func linePositions(count: Int, spread: Float, orientation: simd_quatf) -> ContiguousArray<simd_float3>
    {
        var positions = ContiguousArray<simd_float3>()
        guard count > 0 else { return positions }

        // The orientation is constant across all points, so resolve the local
        // +X axis into world space once; each point is then x * xAxis.
        let xAxis = matrix_float3x3(orientation).columns.0

        let step = count > 1 ? spread / Float(count - 1) : 0
        var x = count > 1 ? -spread * 0.5 : 0

        positions.reserveCapacity(count)
        for _ in 0..<count
        {
            positions.append(x * xAxis)
            x += step
        }
        return positions
    }

    /// `count` points around a ring or arc of `radius`, spanning `arcRadians`
    /// centred on local +X. Closed spaces them evenly with the first and last
    /// apart, so the spacing stays continuous as the arc animates. Open is
    /// endpoint-inclusive: the first and last sit at the arc's ends. A single
    /// open point sits at the arc's centre.
    static func ringPositions(count: Int, radius: Float, arcRadians: Float, closed: Bool, orientation: simd_quatf) -> ContiguousArray<simd_float3>
    {
        var positions = ContiguousArray<simd_float3>()
        guard count > 0 else { return positions }

        // The orientation is constant across all points, so resolve the ring's
        // local X/Y axes into world space once; each point is then a linear
        // combination of them.
        let basis = matrix_float3x3(orientation)
        let xAxis = basis.columns.0
        let yAxis = basis.columns.1

        let step: Float
        var theta: Float
        if closed
        {
            step = arcRadians / Float(count)
            theta = -arcRadians * 0.5 + step * 0.5
        }
        else if count > 1
        {
            step = arcRadians / Float(count - 1)
            theta = -arcRadians * 0.5
        }
        else
        {
            step = 0
            theta = 0
        }

        positions.reserveCapacity(count)
        for _ in 0..<count
        {
            positions.append((radius * cos(theta)) * xAxis + (radius * sin(theta)) * yAxis)
            theta += step
        }
        return positions
    }

    /// `columns` × `rows` points on a grid centred on the origin, in row-major
    /// order: row 0 first, columns along local +X, rows along local +Y.
    static func gridPositions(columns: Int, rows: Int, columnSpacing: Float, rowSpacing: Float, orientation: simd_quatf) -> ContiguousArray<simd_float3>
    {
        var positions = ContiguousArray<simd_float3>()
        guard columns > 0, rows > 0 else { return positions }

        // The orientation is constant across all points, so resolve the grid's
        // local X/Y axes into world space once; each point is x * xAxis plus a
        // per-row y term hoisted out of the inner loop.
        let basis = matrix_float3x3(orientation)
        let xAxis = basis.columns.0
        let yAxis = basis.columns.1

        let xOrigin = -Float(columns - 1) * 0.5 * columnSpacing
        let yOrigin = -Float(rows - 1) * 0.5 * rowSpacing

        positions.reserveCapacity(columns * rows)
        for row in 0..<rows
        {
            let yTerm = (yOrigin + Float(row) * rowSpacing) * yAxis
            for column in 0..<columns
            {
                let x = xOrigin + Float(column) * columnSpacing
                positions.append(x * xAxis + yTerm)
            }
        }
        return positions
    }
}
