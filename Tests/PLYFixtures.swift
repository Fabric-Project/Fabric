//
//  PLYFixtures.swift
//  Fabric
//

import Foundation

/// A binary little-endian 3DGS .ply with `count` splats and `restPerChannel` SH coefficients
/// per channel; splat i has position (i, 2i, 3i), log scale ln(0.1·(i+1)), identity rotation
/// written as rot_0 = 2 (unnormalized w), opacity logit 0, f_dc = i, f_rest_j = j + 100·i.
func makePLY(count: Int, restPerChannel: Int) -> Data
{
    var header = "ply\nformat binary_little_endian 1.0\nelement vertex \(count)\n"
    var names = ["x", "y", "z", "nx", "ny", "nz", "f_dc_0", "f_dc_1", "f_dc_2"]
    names += (0..<(restPerChannel * 3)).map { "f_rest_\($0)" }
    names += ["opacity", "scale_0", "scale_1", "scale_2", "rot_0", "rot_1", "rot_2", "rot_3"]
    for name in names { header += "property float \(name)\n" }
    header += "end_header\n"

    var data = Data(header.utf8)
    for i in 0..<count
    {
        let f = Float(i)
        var values: [Float] = [f, 2 * f, 3 * f, 0, 0, 0, f, f, f]
        values += (0..<(restPerChannel * 3)).map { Float($0) + 100 * f }
        let logScale = log(0.1 * (f + 1))
        values += [0, logScale, logScale, logScale, 2, 0, 0, 0]
        values.withUnsafeBytes { data.append(contentsOf: $0) }
    }
    return data
}

/// A binary little-endian .ply with one `vertex` element: `properties` as (PLY type, name), and one
/// row of values per vertex, written in each property's type.
func makeVertexPLY(_ properties: [(type: String, name: String)], rows: [[Double]]) -> Data
{
    var header = "ply\nformat binary_little_endian 1.0\nelement vertex \(rows.count)\n"
    for property in properties { header += "property \(property.type) \(property.name)\n" }
    header += "end_header\n"
    var data = Data(header.utf8)
    for row in rows
    {
        for (property, value) in zip(properties, row)
        {
            switch property.type
            {
            case "uchar": data.append(UInt8(value))
            case "ushort": withUnsafeBytes(of: UInt16(value).littleEndian) { data.append(contentsOf: $0) }
            case "double": withUnsafeBytes(of: value.bitPattern.littleEndian) { data.append(contentsOf: $0) }
            default: withUnsafeBytes(of: Float(value).bitPattern.littleEndian) { data.append(contentsOf: $0) }
            }
        }
    }
    return data
}

