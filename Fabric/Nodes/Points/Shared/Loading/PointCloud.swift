//
//  PointCloud.swift
//  Fabric
//

import Foundation

/// A point cloud as decoded from a file: positions, and whatever per-point data the file has.
///
/// Every array is packed: positions and normals 3 floats per point, colors 4 (rgb 0–1, alpha 0–1),
/// intensities 1, as the file gave it (not normalized). A missing array means the file had none.
struct PointCloud
{
    var count: Int
    var positions: [Float]
    var colors: [Float]?
    var normals: [Float]?
    var intensities: [Float]?

    init(count: Int, positions: [Float], colors: [Float]?, normals: [Float]?, intensities: [Float]?)
    {
        self.count = count
        self.positions = positions
        self.colors = colors
        self.normals = normals
        self.intensities = intensities
    }

    /// Turns positions and normals from `orientation` into Fabric's y-up frame.
    mutating func reorient(_ orientation: PointOrientation)
    {
        let turn: (inout [Float], Int) -> Void
        switch orientation
        {
        case .asStored:
            return
        case .zUp:
            // (x, y, z) -> (x, z, -y)
            turn = { values, i in
                let y = values[i + 1]
                values[i + 1] = values[i + 2]
                values[i + 2] = -y
            }
        case .flipYZ:
            turn = { values, i in
                values[i + 1] = -values[i + 1]
                values[i + 2] = -values[i + 2]
            }
        }
        for i in stride(from: 0, to: count * 3, by: 3) { turn(&positions, i) }
        if var normals
        {
            for i in stride(from: 0, to: count * 3, by: 3) { turn(&normals, i) }
            self.normals = normals
        }
    }
}

/// The point-cloud files Point Loader reads, by extension.
enum PointCloudFormat: String, CaseIterable, Sendable
{
    case ply
    case pcd
    case xyz
    case pts

    init?(url: URL)
    {
        self.init(rawValue: url.pathExtension.lowercased())
    }
}

/// How a cloud's stored axes turn into Fabric's y-up.
enum PointOrientation: String, CaseIterable, Sendable
{
    case asStored = "As Stored"
    /// Z up, as scanners, ROS and PCL store clouds: (x, y, z) -> (x, z, -y).
    case zUp = "Z Up"
    /// Turn 180° about X, for y-down captures: (x, y, z) -> (x, -y, -z).
    case flipYZ = "Flip Y/Z"
}

enum PointCloudReader
{
    static func read(url: URL) throws -> PointCloud
    {
        guard let format = PointCloudFormat(url: url) else
        {
            throw SplatReadError.unsupportedFormat("point cloud extension '.\(url.pathExtension)'")
        }
        return try read(data: Data(contentsOf: url, options: .mappedIfSafe), format: format)
    }

    static func read(data: Data, format: PointCloudFormat) throws -> PointCloud
    {
        switch format
        {
        case .ply: return try PLYPointReader.read(data)
        case .xyz: return try XYZPointReader.read(data, isPTS: false)
        case .pts: return try XYZPointReader.read(data, isPTS: true)
        case .pcd: return try PCDPointReader.read(data)
        }
    }
}
