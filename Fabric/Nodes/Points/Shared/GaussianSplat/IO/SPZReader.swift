//
//  SPZReader.swift
//  Fabric
//

import Foundation
import Compression
import simd

/// Reads Niantic's .spz: a gzip stream holding a 16-byte header and then each attribute for every
/// splat in turn (not interleaved).
///
/// Header, little-endian: magic `0x5053474E` ("NGSP"), version (1-3), point count, SH degree
/// (uint8), fractional bits (uint8), flags (uint8, bit 0 antialiased), reserved (uint8).
///
/// Body: positions (24-bit fixed point ×3; float16 ×3 in version 1), alphas (uint8), colors
/// (uint8 ×3), scales (uint8 ×3), rotations (version 3: 4 bytes smallest-three; else 3 bytes
/// x, y, z), then SH (uint8, coefficient-major, RGB-interleaved).
///
/// SPZ is stored right-up-back, Fabric's frame, so it needs no flip.
enum SPZReader
{
    static let magic: UInt32 = 0x5053_474E
    static let headerLength = 16
    static let maxPoints = 10_000_000
    /// The scale SPZ quantizes the DC color by.
    static let colorScale: Float = 0.15

    static func read(_ fileData: Data) throws -> SplatScene
    {
        let data = try Gzip.isGzip(fileData) ? Gzip.decompress(fileData) : fileData
        guard data.count >= headerLength else { throw SplatReadError.unexpectedEndOfFile }

        return try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) -> SplatScene in
            let base = raw.baseAddress!
            let fileMagic = UInt32(littleEndian: base.loadUnaligned(as: UInt32.self))
            let version = Int(UInt32(littleEndian: (base + 4).loadUnaligned(as: UInt32.self)))
            let count = Int(UInt32(littleEndian: (base + 8).loadUnaligned(as: UInt32.self)))
            let shDegree = Int(base.load(fromByteOffset: 12, as: UInt8.self))
            let fractionalBits = Int(base.load(fromByteOffset: 13, as: UInt8.self))
            let flags = base.load(fromByteOffset: 14, as: UInt8.self)

            guard fileMagic == magic else { throw SplatReadError.malformedHeader("bad SPZ magic") }
            guard (1...3).contains(version) else { throw SplatReadError.unsupportedFormat("SPZ version \(version)") }
            guard count <= maxPoints else { throw SplatReadError.unsupportedFormat("SPZ with \(count) points") }
            guard shDegree <= 3 else { throw SplatReadError.unsupportedFormat("SPZ SH degree \(shDegree)") }

            let coefficients = SplatScene.shCoefficients(forDegree: shDegree)
            let positionBytes = version == 1 ? 6 : 9
            let rotationBytes = version >= 3 ? 4 : 3

            let positionsStart = headerLength
            let alphasStart = positionsStart + count * positionBytes
            let colorsStart = alphasStart + count
            let scalesStart = colorsStart + count * 3
            let rotationsStart = scalesStart + count * 3
            let shStart = rotationsStart + count * rotationBytes
            let end = shStart + count * coefficients * 3
            guard data.count >= end else { throw SplatReadError.unexpectedEndOfFile }

            var scene = SplatScene(count: count, shDegree: shDegree, antialiased: flags & 0x1 != 0)
            let fixedScale = 1 / Float(1 << fractionalBits)

            for i in 0..<count
            {
                // Position.
                if version == 1
                {
                    for c in 0..<3
                    {
                        let bits = UInt16(littleEndian: (base + positionsStart + i * 6 + c * 2).loadUnaligned(as: UInt16.self))
                        scene.positions[i * 3 + c] = floatFromHalfBits(bits)
                    }
                }
                else
                {
                    for c in 0..<3
                    {
                        let p = base + positionsStart + i * 9 + c * 3
                        var fixed = Int32(p.load(as: UInt8.self))
                            | (Int32(p.load(fromByteOffset: 1, as: UInt8.self)) << 8)
                            | (Int32(p.load(fromByteOffset: 2, as: UInt8.self)) << 16)
                        // Sign-extend the 24 bits.
                        if fixed & 0x80_0000 != 0 { fixed |= ~0xFF_FFFF }
                        scene.positions[i * 3 + c] = Float(fixed) * fixedScale
                    }
                }

                // Opacity, stored already through the sigmoid.
                scene.colors[i * 4 + 3] = Float(base.load(fromByteOffset: alphasStart + i, as: UInt8.self)) / 255

                // DC color.
                for c in 0..<3
                {
                    let byte = Float(base.load(fromByteOffset: colorsStart + i * 3 + c, as: UInt8.self))
                    let dc = (byte / 255 - 0.5) / colorScale
                    scene.colors[i * 4 + c] = 0.5 + shC0 * dc
                }

                // Log scale.
                for c in 0..<3
                {
                    let byte = Float(base.load(fromByteOffset: scalesStart + i * 3 + c, as: UInt8.self))
                    scene.scales[i * 3 + c] = exp(byte / 16 - 10)
                }

                // Rotation, x y z w.
                var q = SIMD4<Float>(0, 0, 0, 1)
                if version >= 3
                {
                    q = unpackSmallestThree(base + rotationsStart + i * 4)
                }
                else
                {
                    var xyz = SIMD3<Float>(repeating: 0)
                    for c in 0..<3
                    {
                        xyz[c] = Float(base.load(fromByteOffset: rotationsStart + i * 3 + c, as: UInt8.self)) / 127.5 - 1
                    }
                    q = SIMD4<Float>(xyz, sqrt(max(0, 1 - simd_length_squared(xyz))))
                }
                let length = simd_length(q)
                q = length > 0 ? q / length : SIMD4<Float>(0, 0, 0, 1)
                for c in 0..<4 { scene.rotations[i * 4 + c] = q[c] }

                // SH: already coefficient-major and RGB-interleaved.
                for j in 0..<(coefficients * 3)
                {
                    let byte = Float(base.load(fromByteOffset: shStart + i * coefficients * 3 + j, as: UInt8.self))
                    scene.shRest[i * coefficients * 3 + j] = halfBits((byte - 128) / 128)
                }
            }
            return scene
        }
    }

    /// Version 3's quaternion: the top 2 bits name the largest component; the other three are
    /// 10 bits each (sign, then 9 bits of magnitude scaled to ±1/√2), packed from the last
    /// component down. The largest is what's left of unit length.
    static func unpackSmallestThree(_ pointer: UnsafeRawPointer) -> SIMD4<Float>
    {
        let mask: UInt32 = (1 << 9) - 1
        var packed = UInt32(littleEndian: pointer.loadUnaligned(as: UInt32.self))
        let largest = Int(packed >> 30)
        var q = SIMD4<Float>(repeating: 0)
        var sumSquares: Float = 0
        for i in stride(from: 3, through: 0, by: -1) where i != largest
        {
            let magnitude = packed & mask
            let negative = (packed >> 9) & 1
            packed >>= 10
            var value = Float(0.5.squareRoot()) * Float(magnitude) / Float(mask)
            if negative == 1 { value = -value }
            q[i] = value
            sumSquares += value * value
        }
        q[largest] = sqrt(max(0, 1 - sumSquares))
        return q
    }
}

/// Gzip, decoded with the Compression framework's raw DEFLATE after skipping the gzip header.
enum Gzip
{
    /// The most a splat file may decompress to: SPZ's 10M-point limit at SH degree 3 is about
    /// 650 MB, so anything past 1 GiB is malformed or hostile.
    static let maxDecompressedSize = 1 << 30

    static func isGzip(_ data: Data) -> Bool
    {
        data.count >= 2 && data[data.startIndex] == 0x1F && data[data.startIndex + 1] == 0x8B
    }

    static func decompress(_ data: Data) throws -> Data
    {
        guard data.count >= 18, isGzip(data) else { throw SplatReadError.decompressionFailed }
        let start = data.startIndex
        guard data[start + 2] == 8 else { throw SplatReadError.decompressionFailed } // DEFLATE
        let flags = data[start + 3]
        var offset = start + 10
        if flags & 0x04 != 0
        {
            // FEXTRA: 2-byte length then that many bytes.
            guard offset + 2 <= data.endIndex else { throw SplatReadError.decompressionFailed }
            offset += 2 + Int(data[offset]) + Int(data[offset + 1]) << 8
        }
        if flags & 0x08 != 0
        {
            // FNAME: zero-terminated.
            while offset < data.endIndex, data[offset] != 0 { offset += 1 }
            offset += 1
        }
        if flags & 0x10 != 0
        {
            // FCOMMENT: zero-terminated.
            while offset < data.endIndex, data[offset] != 0 { offset += 1 }
            offset += 1
        }
        if flags & 0x02 != 0 { offset += 2 } // FHCRC
        guard offset < data.endIndex - 8 else { throw SplatReadError.decompressionFailed }

        // ISIZE (the trailer's last 4 bytes) is the size mod 2^32: a good first guess.
        let isize = data.withUnsafeBytes { raw in
            UInt32(littleEndian: (raw.baseAddress! + raw.count - 4).loadUnaligned(as: UInt32.self))
        }

        let deflate = data[offset..<(data.endIndex - 8)]
        return try inflate(deflate, expectedSize: Int(isize))
    }

    /// Raw DEFLATE, as gzip and ZIP both hold it.
    static func inflate(_ input: Data, expectedSize: Int) throws -> Data
    {
        let chunk = 1 << 20
        var output = Data()
        // The size comes from the file, so it's only a hint, and capped like the output.
        output.reserveCapacity(min(max(expectedSize, chunk), maxDecompressedSize))

        let streamPointer = UnsafeMutablePointer<compression_stream>.allocate(capacity: 1)
        defer { streamPointer.deallocate() }
        guard compression_stream_init(streamPointer, COMPRESSION_STREAM_DECODE, COMPRESSION_ZLIB) == COMPRESSION_STATUS_OK else
        {
            throw SplatReadError.decompressionFailed
        }
        defer { compression_stream_destroy(streamPointer) }

        let destination = UnsafeMutablePointer<UInt8>.allocate(capacity: chunk)
        defer { destination.deallocate() }

        try input.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            streamPointer.pointee.src_ptr = raw.bindMemory(to: UInt8.self).baseAddress!
            streamPointer.pointee.src_size = raw.count

            while true
            {
                streamPointer.pointee.dst_ptr = destination
                streamPointer.pointee.dst_size = chunk
                let status = compression_stream_process(streamPointer, Int32(COMPRESSION_STREAM_FINALIZE.rawValue))
                let produced = chunk - streamPointer.pointee.dst_size
                if produced > 0 { output.append(destination, count: produced) }
                guard output.count <= maxDecompressedSize else { throw SplatReadError.decompressionFailed }
                switch status
                {
                case COMPRESSION_STATUS_OK:
                    continue
                case COMPRESSION_STATUS_END:
                    return
                default:
                    throw SplatReadError.decompressionFailed
                }
            }
        }
        return output
    }
}
