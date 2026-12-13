//
//  PLYPointReader.swift
//  Fabric
//

import Foundation

/// Reads any .ply's vertices as a point cloud: `x y z`, plus
///
/// - color from `f_dc_0..2` (a Gaussian splat file's base color, alpha from `opacity`), else
///   `red green blue` or `diffuse_red diffuse_green diffuse_blue`, alpha from `alpha`;
///   uchar is 0–255, ushort 0–65535, floats 0–1
/// - normals from `nx ny nz`, unless every one is zero (as 3DGS files write them)
/// - intensity from `intensity` or `scalar_intensity`
enum PLYPointReader
{
    static func read(_ data: Data) throws -> PointCloud
    {
        let file = try PLYFile(data: data)
        let properties = file.properties

        guard let px = properties["x"], let py = properties["y"], let pz = properties["z"] else
        {
            throw SplatReadError.missingProperty("x/y/z")
        }

        func all(_ names: [String]) -> [PLYProperty]? 
        {
            let found = names.compactMap { properties[$0] }
            return found.count == names.count ? found : nil
        }
        let dc = all(["f_dc_0", "f_dc_1", "f_dc_2"])
        let rgb = all(["red", "green", "blue"]) ?? all(["diffuse_red", "diffuse_green", "diffuse_blue"])
        let alpha = dc != nil ? properties["opacity"] : properties["alpha"]
        let normal = all(["nx", "ny", "nz"])
        let intensity = properties["intensity"] ?? properties["scalar_intensity"]

        let count = file.vertexCount
        var cloud = PointCloud(count: count, positions: [Float](repeating: 0, count: count * 3),
                               colors: dc != nil || rgb != nil ? [Float](repeating: 1, count: count * 4) : nil,
                               normals: normal != nil ? [Float](repeating: 0, count: count * 3) : nil,
                               intensities: intensity != nil ? [Float](repeating: 0, count: count) : nil)

        try file.forEachVertex { i, record in
            cloud.positions[i * 3 + 0] = record(px)
            cloud.positions[i * 3 + 1] = record(py)
            cloud.positions[i * 3 + 2] = record(pz)

            if let dc
            {
                for c in 0..<3 { cloud.colors![i * 4 + c] = 0.5 + shC0 * record(dc[c]) }
                if let alpha { cloud.colors![i * 4 + 3] = sigmoid(record(alpha)) }
            }
            else if let rgb
            {
                for c in 0..<3 { cloud.colors![i * 4 + c] = unit(record(rgb[c]), rgb[c].type) }
                if let alpha { cloud.colors![i * 4 + 3] = unit(record(alpha), alpha.type) }
            }
            if let normal
            {
                for c in 0..<3 { cloud.normals![i * 3 + c] = record(normal[c]) }
            }
            if let intensity { cloud.intensities![i] = record(intensity) }
        }

        if let normals = cloud.normals, normals.allSatisfy({ $0 == 0 }) { cloud.normals = nil }
        return cloud
    }

    /// A color channel as 0–1: integers scaled by their type's range, floats as they are.
    @inline(__always) static func unit(_ value: Float, _ type: PLYFile.ScalarType) -> Float
    {
        switch type
        {
        case .uint8: return value / 255
        case .uint16: return value / 65535
        default: return value
        }
    }
}
