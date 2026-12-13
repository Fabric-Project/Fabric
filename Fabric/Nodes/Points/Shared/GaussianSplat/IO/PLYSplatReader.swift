//
//  PLYSplatReader.swift
//  Fabric
//

import Foundation
import simd

/// Reads 3D Gaussian Splatting .ply files (the Inria layout every trainer writes): a `vertex`
/// element (ASCII or binary, see `PLYFile`) with
///
/// - `x y z`
/// - `scale_0..2` (log scale), `rot_0..3` (w, x, y, z, unnormalized), `opacity` (logit)
/// - `f_dc_0..2` (SH DC) or `red green blue` (uchar 0-255, or float 0-1)
/// - optionally `f_rest_0..N-1`: channel-major higher-order SH (all of red's coefficients, then
///   green's, then blue's)
///
/// A plain point cloud (positions and colors, no scales) reads as small round, opaque splats.
enum PLYSplatReader
{
    /// The scale a point-cloud .ply's splats get, in scene units.
    static let pointCloudScale: Float = 0.005

    static func read(_ data: Data) throws -> SplatScene
    {
        let file = try PLYFile(data: data)
        let properties = file.properties

        if properties["packed_position"] != nil || file.elementNames.contains("chunk")
        {
            throw SplatReadError.unsupportedFormat("compressed PLY (PlayCanvas chunk layout)")
        }

        guard let px = properties["x"], let py = properties["y"], let pz = properties["z"] else
        {
            throw SplatReadError.missingProperty("x/y/z")
        }

        let scaleProps = (0..<3).compactMap { properties["scale_\($0)"] }
        let rotProps = (0..<4).compactMap { properties["rot_\($0)"] }
        let opacityProp = properties["opacity"]
        let dcProps = (0..<3).compactMap { properties["f_dc_\($0)"] }
        let rgbProps = ["red", "green", "blue"].compactMap { properties[$0] }

        // The consecutive f_rest_ run from 0.
        var restProps: [PLYProperty] = []
        while let property = properties["f_rest_\(restProps.count)"] { restProps.append(property) }
        let restPerChannel = restProps.count / 3
        let degree = SplatScene.shDegree(forCoefficients: restPerChannel)
        let coefficients = SplatScene.shCoefficients(forDegree: degree)

        let isGaussian = scaleProps.count == 3 && rotProps.count == 4 && opacityProp != nil

        var scene = SplatScene(count: file.vertexCount, shDegree: isGaussian ? degree : 0)

        try file.forEachVertex { i, record in
            scene.positions[i * 3 + 0] = record(px)
            scene.positions[i * 3 + 1] = record(py)
            scene.positions[i * 3 + 2] = record(pz)

            // Color: SH DC, else plain RGB.
            var rgb = SIMD3<Float>(repeating: 1)
            if dcProps.count == 3
            {
                for c in 0..<3 { rgb[c] = 0.5 + shC0 * record(dcProps[c]) }
            }
            else if rgbProps.count == 3
            {
                for c in 0..<3
                {
                    let value = record(rgbProps[c])
                    rgb[c] = rgbProps[c].type == .uint8 ? value / 255 : value
                }
            }

            if isGaussian, let opacityProp
            {
                for c in 0..<3 { scene.scales[i * 3 + c] = exp(record(scaleProps[c])) }

                // rot_0 is w.
                var q = SIMD4<Float>(record(rotProps[1]),
                                     record(rotProps[2]),
                                     record(rotProps[3]),
                                     record(rotProps[0]))
                let length = simd_length(q)
                q = length > 0 ? q / length : SIMD4<Float>(0, 0, 0, 1)
                for c in 0..<4 { scene.rotations[i * 4 + c] = q[c] }

                scene.colors[i * 4 + 3] = sigmoid(record(opacityProp))

                if coefficients > 0
                {
                    // Channel-major in the file; coefficient-major, RGB-interleaved in the scene.
                    for k in 0..<coefficients
                    {
                        for c in 0..<3
                        {
                            let property = restProps[c * restPerChannel + k]
                            scene.shRest[(i * coefficients + k) * 3 + c] = halfBits(record(property))
                        }
                    }
                }
            }
            else
            {
                for c in 0..<3 { scene.scales[i * 3 + c] = pointCloudScale }
                scene.rotations[i * 4 + 3] = 1
                scene.colors[i * 4 + 3] = 1
            }

            for c in 0..<3 { scene.colors[i * 4 + c] = rgb[c] }
        }

        return scene
    }
}
