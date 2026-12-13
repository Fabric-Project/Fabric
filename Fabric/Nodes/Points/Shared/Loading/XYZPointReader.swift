//
//  XYZPointReader.swift
//  Fabric
//

import Foundation

/// Reads text point clouds (.xyz, .pts): one point per line, numbers separated by spaces, tabs or
/// commas. What the columns mean comes from how many the first point has:
///
/// | columns | meaning |
/// |---|---|
/// | 3 | x y z |
/// | 4 | x y z intensity |
/// | 6 | x y z, then normals if every one of the first 1,000 is a unit vector, else r g b |
/// | 7 | x y z intensity r g b (.pts) |
/// | 9 | x y z r g b nx ny nz |
/// | other | x y z; the rest ignored |
///
/// Colors are 0–255 if any of the first 1,000 is above 1, else 0–1. Blank lines, `#` and `//`
/// comments, and lines that don't start with a number (header rows) are skipped, and so is a
/// .pts file's leading point-count line.
enum XYZPointReader
{
    /// How many rows decide whether columns are normals, and how colors are scaled.
    static let sampleRows = 1000

    static func read(_ data: Data, isPTS: Bool) throws -> PointCloud
    {
        var columns = 0
        var raw: [Float] = []
        var values: [Float] = []
        var countLineSkipped = false

        try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            try TextNumbers.forEachLine(bytes, from: 0) { line, number in
                if TextNumbers.isBlank(line) { return true }
                if line.first == 0x23 || (line.count >= 2 && line[0] == 0x2F && line[1] == 0x2F) { return true }

                guard TextNumbers.parse(line, into: &values) else
                {
                    // A header row; a row that starts with numbers and then isn't, is broken.
                    if values.isEmpty { return true }
                    throw SplatReadError.malformedRow(number)
                }
                if values.isEmpty { return true }

                if columns == 0
                {
                    if isPTS, !countLineSkipped, values.count == 1
                    {
                        countLineSkipped = true
                        return true
                    }
                    guard values.count >= 3 else { throw SplatReadError.malformedRow(number) }
                    columns = values.count
                }
                guard values.count >= columns else { throw SplatReadError.malformedRow(number) }
                raw.append(contentsOf: values[0..<columns])
                return true
            }
        }

        guard columns > 0 else { return PointCloud(count: 0, positions: [], colors: nil, normals: nil, intensities: nil) }
        let count = raw.count / columns

        func gather(_ first: Int, _ width: Int) -> [Float]
        {
            var out = [Float](repeating: 0, count: count * width)
            for i in 0..<count { for c in 0..<width { out[i * width + c] = raw[i * columns + first + c] } }
            return out
        }
        func colors(from first: Int) -> [Float]
        {
            let sample = min(count, sampleRows)
            let scale: Float = (0..<sample).contains { i in (0..<3).contains { raw[i * columns + first + $0] > 1 } } ? 1 / 255 : 1
            var out = [Float](repeating: 1, count: count * 4)
            for i in 0..<count { for c in 0..<3 { out[i * 4 + c] = raw[i * columns + first + c] * scale } }
            return out
        }
        func looksLikeNormals(from first: Int) -> Bool
        {
            (0..<min(count, sampleRows)).allSatisfy { i in
                let v = SIMD3<Float>(raw[i * columns + first], raw[i * columns + first + 1], raw[i * columns + first + 2])
                let length = (v * v).sum().squareRoot()
                return v.max() <= 1 && v.min() >= -1 && length >= 0.9 && length <= 1.1
            }
        }

        var cloud = PointCloud(count: count, positions: gather(0, 3), colors: nil, normals: nil, intensities: nil)
        switch columns
        {
        case 4:
            cloud.intensities = gather(3, 1)
        case 6:
            if looksLikeNormals(from: 3) { cloud.normals = gather(3, 3) } else { cloud.colors = colors(from: 3) }
        case 7:
            cloud.intensities = gather(3, 1)
            cloud.colors = colors(from: 4)
        case 9:
            cloud.colors = colors(from: 3)
            cloud.normals = gather(6, 3)
        default:
            break
        }
        return cloud
    }
}
