//
//  PointsFit.swift
//  Fabric
//

import Foundation
import Satin
import simd

/// Center & Fit for loaded points: moves their box to the origin and scales its largest side to
/// 1 unit, by Model Mesh's own matrix. A uniform scale and a move leave rotations, normals and
/// spherical harmonics as they are.
struct PointsFit: Equatable, Sendable
{
    var scale: Float
    var offset: SIMD3<Float>

    static let identity = PointsFit(scale: 1, offset: .zero)

    /// How much of a splat scene's centers the box leaves out at each end of an axis. Captures
    /// scatter a few splats far away, and a box around those too leaves the subject a speck.
    static let splatTrimming: Float = 0.01

    init(scale: Float, offset: SIMD3<Float>)
    {
        self.scale = scale
        self.offset = offset
    }

    /// The fit for packed x y z `positions`, with `trimming` of them left out at each end of each
    /// axis (0 to 0.5). Positions that aren't finite don't count; with none left, the identity.
    init(positions: [Float], trimming: Float)
    {
        let count = positions.count / 3
        // Trimming sorts, so it goes by an even sample of a large scene. Without it, every point counts.
        let step = trimming > 0 ? max(1, count / 200_000) : 1
        var axes: [[Float]] = [[], [], []]
        for i in stride(from: 0, to: count, by: step)
        {
            let x = positions[i * 3], y = positions[i * 3 + 1], z = positions[i * 3 + 2]
            guard x.isFinite, y.isFinite, z.isFinite else { continue }
            axes[0].append(x)
            axes[1].append(y)
            axes[2].append(z)
        }
        guard !axes[0].isEmpty else
        {
            self = .identity
            return
        }

        var bounds = Bounds(min: .zero, max: .zero)
        for c in 0..<3
        {
            if trimming > 0
            {
                axes[c].sort()
                let last = Float(axes[c].count - 1)
                bounds.min[c] = axes[c][Int((last * trimming).rounded(.down))]
                bounds.max[c] = axes[c][Int((last * (1 - trimming)).rounded(.up))]
            }
            else
            {
                bounds.min[c] = axes[c].min()!
                bounds.max[c] = axes[c].max()!
            }
        }
        let matrix = ModelFileLoader.centerAndFitMatrix(for: bounds)
        self.init(scale: matrix.columns.0.x, offset: simd_make_float3(matrix.columns.3))
    }

    func apply(_ position: SIMD3<Float>) -> SIMD3<Float> { position * scale + offset }

    /// Fits packed x y z `positions` in place.
    func apply(to positions: inout [Float])
    {
        for i in stride(from: 0, to: positions.count - 2, by: 3)
        {
            for c in 0..<3 { positions[i + c] = positions[i + c] * scale + offset[c] }
        }
    }

    /// This fit, for the same points turned 180° about X first.
    func flippedYZ() -> PointsFit
    {
        PointsFit(scale: scale, offset: [offset.x, -offset.y, -offset.z])
    }

    /// As the 4D kernels take it: the offset, then the scale.
    var packed: SIMD4<Float> { SIMD4(offset, scale) }
}

extension PointCloud
{
    /// Centers the cloud on the origin with its largest side 1 unit.
    mutating func centerAndFit()
    {
        PointsFit(positions: positions, trimming: 0).apply(to: &positions)
    }
}

extension SplatScene
{
    /// Centers the scene on the origin with its largest side 1 unit, strays aside; its splats
    /// shrink or grow with it.
    mutating func centerAndFit()
    {
        let fit = PointsFit(positions: positions, trimming: PointsFit.splatTrimming)
        fit.apply(to: &positions)
        for i in scales.indices { scales[i] *= fit.scale }
    }
}
