//
//  DotSplatReader.swift
//  Fabric
//

import Foundation
import simd

/// Reads antimatter15's .splat: a header-less run of 32-byte records,
///
/// | bytes | field |
/// |---|---|
/// | 0-11 | position, 3 × float32 |
/// | 12-23 | scale, 3 × float32, linear |
/// | 24-27 | r, g, b, a: uint8 (color as displayed; a is opacity) |
/// | 28-31 | rotation w, x, y, z: uint8, `q * 128 + 128` |
///
/// No spherical harmonics.
enum DotSplatReader
{
    static let recordLength = 32

    static func read(_ data: Data) throws -> SplatScene
    {
        guard data.count % recordLength == 0 else { throw SplatReadError.unexpectedEndOfFile }
        let count = data.count / recordLength
        var scene = SplatScene(count: count, shDegree: 0)

        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            let base = raw.baseAddress!
            for i in 0..<count
            {
                let record = base + i * recordLength
                for c in 0..<3
                {
                    scene.positions[i * 3 + c] = Float(bitPattern: UInt32(littleEndian: (record + c * 4).loadUnaligned(as: UInt32.self)))
                    scene.scales[i * 3 + c] = Float(bitPattern: UInt32(littleEndian: (record + 12 + c * 4).loadUnaligned(as: UInt32.self)))
                }
                for c in 0..<4
                {
                    scene.colors[i * 4 + c] = Float(record.load(fromByteOffset: 24 + c, as: UInt8.self)) / 255
                }

                let w = Float(record.load(fromByteOffset: 28, as: UInt8.self)) - 128
                let x = Float(record.load(fromByteOffset: 29, as: UInt8.self)) - 128
                let y = Float(record.load(fromByteOffset: 30, as: UInt8.self)) - 128
                let z = Float(record.load(fromByteOffset: 31, as: UInt8.self)) - 128
                var q = SIMD4<Float>(x, y, z, w)
                let length = simd_length(q)
                q = length > 0 ? q / length : SIMD4<Float>(0, 0, 0, 1)
                for c in 0..<4 { scene.rotations[i * 4 + c] = q[c] }
            }
        }
        return scene
    }
}
