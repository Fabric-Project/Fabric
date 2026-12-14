//
//  SplatScene.swift
//  Fabric
//

import Foundation
import simd

/// A Gaussian splat scene as decoded from a file, in the layout the GPU reads, before it is
/// published as Points.
///
/// Every array is packed with no padding: positions and scales are 3 floats per splat, rotations
/// and colors 4. Rotations are unit quaternions stored x, y, z, w. Scales are linear (already
/// exponentiated). A color's rgb is the splat's view-independent color, `0.5 + SH_C0 * f_dc`, in
/// the space the scene was trained in (display sRGB for standard 3DGS); its alpha is linear
/// opacity (already through the sigmoid).
///
/// Higher-order spherical harmonics are stored as half-float bit patterns, coefficient-major and
/// RGB-interleaved: splat `i`'s coefficient `k` (0-based, after the DC term) for channel `c` is at
/// `(i * shCoefficients + k) * 3 + c`.
struct SplatScene
{
    var count: Int
    var positions: [Float]
    var scales: [Float]
    var rotations: [Float]
    var colors: [Float]
    /// 0 to 3. Degree 0 has no `shRest`.
    var shDegree: Int
    var shRest: [UInt16]
    /// Splats trained with a 2D antialiasing filter (Mip-Splatting / SPZ's antialiased flag).
    /// Their opacity needs the filter's compensation when drawn.
    var antialiased: Bool

    /// Coefficients per channel after the DC term for `degree`: 0, 3, 8 or 15.
    static func shCoefficients(forDegree degree: Int) -> Int
    {
        (degree + 1) * (degree + 1) - 1
    }

    /// The highest degree whose coefficients fit in `coefficients` per channel, capped at 3.
    static func shDegree(forCoefficients coefficients: Int) -> Int
    {
        var degree = 0
        while degree < 3, shCoefficients(forDegree: degree + 1) <= coefficients { degree += 1 }
        return degree
    }

    var shCoefficients: Int { Self.shCoefficients(forDegree: shDegree) }

    init(count: Int, shDegree: Int, antialiased: Bool = false)
    {
        self.count = count
        self.shDegree = shDegree
        self.antialiased = antialiased
        positions = [Float](repeating: 0, count: count * 3)
        scales = [Float](repeating: 0, count: count * 3)
        rotations = [Float](repeating: 0, count: count * 4)
        colors = [Float](repeating: 0, count: count * 4)
        shRest = [UInt16](repeating: 0, count: count * Self.shCoefficients(forDegree: shDegree) * 3)
    }
}

// MARK: - Shared conventions

/// The zeroth-order SH basis constant: the DC term's weight.
let shC0: Float = 0.28209479177387814

@inline(__always) func sigmoid(_ x: Float) -> Float { 1 / (1 + exp(-x)) }

/// The sign each SH basis function (after DC, degrees 1-3, in the standard 3DGS order) takes when
/// the frame is turned 180° about X, (x, y, z) -> (x, -y, -z).
///
/// Band 1 is y, z, x; band 2 is xy, yz, 3z²-1, xz, x²-y²; band 3 is y(3x²-y²), xyz, y(5z²-1),
/// z(5z²-3), x(5z²-1), z(x²-y²), x(x²-3y²). A basis function flips when it is odd in y and z combined.
let shFlipYZSigns: [Float] = [
    -1, -1, 1,
    -1, 1, 1, -1, 1,
    -1, 1, -1, -1, 1, -1, 1,
]

/// How a reader orients a scene.
enum SplatOrientation: String, CaseIterable, Sendable
{
    /// The usual frame for each format: 3DGS .ply, .splat and .sog are COLMAP's right-down-forward and
    /// are turned to Fabric's y-up; .spz is already right-up-back.
    case automatic = "Auto"
    case asStored = "As Stored"
    /// Turn 180° about X: (x, y, z) -> (x, -y, -z).
    case flipYZ = "Flip Y/Z"
}

extension SplatScene
{
    /// Turns the scene 180° about X: positions, rotations and SH coefficients.
    mutating func flipYZ()
    {
        for i in 0..<count
        {
            positions[i * 3 + 1] = -positions[i * 3 + 1]
            positions[i * 3 + 2] = -positions[i * 3 + 2]

            // q' = (180° about X) * q. With q = (x, y, z, w) and the turn (1, 0, 0, 0):
            // w' = -x, x' = w, y' = -z, z' = y.
            let x = rotations[i * 4 + 0], y = rotations[i * 4 + 1], z = rotations[i * 4 + 2], w = rotations[i * 4 + 3]
            rotations[i * 4 + 0] = w
            rotations[i * 4 + 1] = -z
            rotations[i * 4 + 2] = y
            rotations[i * 4 + 3] = -x
        }

        let coefficients = shCoefficients
        guard coefficients > 0 else { return }
        for i in 0..<count
        {
            for k in 0..<coefficients where shFlipYZSigns[k] < 0
            {
                for c in 0..<3
                {
                    let index = (i * coefficients + k) * 3 + c
                    // Flip the sign bit of the half.
                    shRest[index] ^= 0x8000
                }
            }
        }
    }

    /// Drops splats whose opacity is below `minimumOpacity`. Cheap pruning: such splats rarely
    /// contribute a visible pixel but still cost a sort slot and a draw.
    mutating func prune(minimumOpacity: Float)
    {
        guard minimumOpacity > 0 else { return }
        let coefficients = shCoefficients
        var kept = 0
        for i in 0..<count where colors[i * 4 + 3] >= minimumOpacity
        {
            if kept != i
            {
                for c in 0..<3 { positions[kept * 3 + c] = positions[i * 3 + c]; scales[kept * 3 + c] = scales[i * 3 + c] }
                for c in 0..<4 { rotations[kept * 4 + c] = rotations[i * 4 + c]; colors[kept * 4 + c] = colors[i * 4 + c] }
                for c in 0..<(coefficients * 3) { shRest[kept * coefficients * 3 + c] = shRest[i * coefficients * 3 + c] }
            }
            kept += 1
        }
        count = kept
        positions.removeSubrange((kept * 3)...)
        scales.removeSubrange((kept * 3)...)
        rotations.removeSubrange((kept * 4)...)
        colors.removeSubrange((kept * 4)...)
        shRest.removeSubrange((kept * coefficients * 3)...)
    }

    /// Keeps SH up to `degree`, dropping the higher bands' memory.
    mutating func limitSHDegree(to degree: Int)
    {
        let newDegree = max(0, min(degree, shDegree))
        guard newDegree < shDegree else { return }
        let old = shCoefficients
        let new = Self.shCoefficients(forDegree: newDegree)
        var reduced = [UInt16](repeating: 0, count: count * new * 3)
        if new > 0
        {
            for i in 0..<count
            {
                for j in 0..<(new * 3) { reduced[i * new * 3 + j] = shRest[i * old * 3 + j] }
            }
        }
        shRest = reduced
        shDegree = newDegree
    }

    /// The box around every position, or nil when there are none.
    var boundingBox: (min: SIMD3<Float>, max: SIMD3<Float>)?
    {
        guard count > 0 else { return nil }
        var lo = SIMD3<Float>(repeating: .greatestFiniteMagnitude)
        var hi = SIMD3<Float>(repeating: -.greatestFiniteMagnitude)
        for i in 0..<count
        {
            let p = SIMD3<Float>(positions[i * 3], positions[i * 3 + 1], positions[i * 3 + 2])
            guard p.x.isFinite, p.y.isFinite, p.z.isFinite else { continue }
            lo = simd_min(lo, p)
            hi = simd_max(hi, p)
        }
        return (lo, hi)
    }
}

// MARK: - Half floats

/// Float to IEEE half bits, round to nearest even, saturating to infinity. Done by hand so
/// Fabric builds where Swift's Float16 isn't available (Intel macOS).
@inline(__always) func halfBits(_ value: Float) -> UInt16
{
    let bits = value.bitPattern
    let sign = UInt16((bits >> 16) & 0x8000)
    let exponent = Int((bits >> 23) & 0xFF)
    var mantissa = bits & 0x7F_FFFF

    if exponent == 0xFF
    {
        // Infinity or NaN.
        return sign | 0x7C00 | (mantissa != 0 ? 0x200 : 0)
    }

    let halfExponent = exponent - 127 + 15
    if halfExponent >= 0x1F { return sign | 0x7C00 }
    if halfExponent <= 0
    {
        // Subnormal or zero.
        if halfExponent < -10 { return sign }
        mantissa |= 0x80_0000
        let shift = UInt32(14 - halfExponent)
        var halfMantissa = mantissa >> shift
        let remainder = mantissa & ((1 << shift) - 1)
        let halfway = UInt32(1) << (shift - 1)
        if remainder > halfway || (remainder == halfway && (halfMantissa & 1) == 1) { halfMantissa += 1 }
        return sign | UInt16(halfMantissa)
    }

    var result = UInt32(sign) | (UInt32(halfExponent) << 10) | (mantissa >> 13)
    let remainder = mantissa & 0x1FFF
    if remainder > 0x1000 || (remainder == 0x1000 && (result & 1) == 1) { result += 1 }
    return UInt16(truncatingIfNeeded: result)
}

/// IEEE half bits to Float.
@inline(__always) func floatFromHalfBits(_ bits: UInt16) -> Float
{
    let sign = UInt32(bits & 0x8000) << 16
    let exponent = UInt32(bits >> 10) & 0x1F
    let mantissa = UInt32(bits & 0x03FF)
    switch exponent
    {
    case 0:
        return Float(sign: sign == 0 ? .plus : .minus, exponent: -24, significand: Float(mantissa))
    case 0x1F:
        return Float(bitPattern: sign | 0x7F80_0000 | (mantissa << 13))
    default:
        return Float(bitPattern: sign | ((exponent + 112) << 23) | (mantissa << 13))
    }
}

// MARK: - Errors

enum SplatReadError: Error, Equatable, CustomStringConvertible
{
    case unsupportedFormat(String)
    case malformedHeader(String)
    case missingProperty(String)
    case unexpectedEndOfFile
    /// A text file's line, 1-based, that isn't the numbers the file's other rows are.
    case malformedRow(Int)
    case decompressionFailed

    var description: String
    {
        switch self
        {
        case .unsupportedFormat(let detail): return "Unsupported splat file: \(detail)"
        case .malformedHeader(let detail): return "Malformed splat header: \(detail)"
        case .missingProperty(let name): return "Splat file is missing the '\(name)' property"
        case .unexpectedEndOfFile: return "Splat file ended early"
        case .malformedRow(let line): return "Malformed row on line \(line)"
        case .decompressionFailed: return "Could not decompress the splat file"
        }
    }
}

// MARK: - Reading

enum SplatFileFormat: String, CaseIterable, Sendable
{
    case ply
    case splat
    case spz
    case sog

    init?(url: URL)
    {
        self.init(rawValue: url.pathExtension.lowercased())
    }
}

enum SplatReader
{
    /// Reads the scene at `url`, by its extension, oriented by `orientation`.
    static func read(url: URL, orientation: SplatOrientation = .automatic) throws -> SplatScene
    {
        guard let format = SplatFileFormat(url: url) else
        {
            throw SplatReadError.unsupportedFormat("unknown extension .\(url.pathExtension)")
        }
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        return try read(data: data, format: format, orientation: orientation)
    }

    static func read(data: Data, format: SplatFileFormat, orientation: SplatOrientation = .automatic) throws -> SplatScene
    {
        var scene: SplatScene
        let storedIsColmap: Bool
        switch format
        {
        case .ply:
            scene = try PLYSplatReader.read(data)
            storedIsColmap = true
        case .splat:
            scene = try DotSplatReader.read(data)
            storedIsColmap = true
        case .spz:
            scene = try SPZReader.read(data)
            storedIsColmap = false
        case .sog:
            scene = try SOGReader.read(data)
            storedIsColmap = true
        }

        switch orientation
        {
        case .automatic where storedIsColmap, .flipYZ:
            scene.flipYZ()
        case .automatic, .asStored:
            break
        }
        return scene
    }
}
