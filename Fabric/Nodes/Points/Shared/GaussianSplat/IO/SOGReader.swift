//
//  SOGReader.swift
//  Fabric
//

import Foundation
import ImageIO
import simd

/// Reads PlayCanvas's bundled .sog, versions 2 and 3: a ZIP of `meta.json` and lossless WebP
/// images whose pixels are the splats' quantized attributes. Splat `i` is pixel `i`, row-major
/// from the top left, of every image but the SH palette.
/// https://developer.playcanvas.com/user-manual/gaussian-splatting/formats/sog/
///
/// Positions are 16 bits per axis over two images, in symmetric-log space. Scales, DC colors and
/// SH are bytes into 256-entry codebooks, SH through a palette of whole coefficient sets.
/// The versions differ in rotation, opacity and SH label width.
///
/// Version 3's opacity goes up to 1.5625 and its SH to band 4: they are clamped to 1 and cut to
/// band 3, which is what the material draws. SOG keeps 3DGS .ply's frame.
enum SOGReader
{
    static let maxPoints = 50_000_000

    private struct Meta: Decodable
    {
        struct Means: Decodable { let mins: [Float]; let maxs: [Float]; let files: [String] }
        struct Coded: Decodable { let codebook: [Float]; let files: [String] }
        struct Files: Decodable { let files: [String] }
        struct Harmonics: Decodable { let count: Int; let bands: Int; let codebook: [Float]; let files: [String] }

        let count: Int
        let model: String?
        let means: Means
        let scales: Coded
        let quats: Files
        let sh0: Coded
        let shN: Harmonics?
    }

    private struct Version: Decodable { let version: Int? }

    static func read(_ data: Data) throws -> SplatScene
    {
        let archive = try ZipArchive(data)
        // At the root, or in the folder that was zipped.
        guard let metaName = archive.names.filter({ $0 == "meta.json" || $0.hasSuffix("/meta.json") }).min(by: { $0.count < $1.count }) else
        {
            throw SplatReadError.malformedHeader("no meta.json in the .sog")
        }
        let folder = String(metaName.dropLast("meta.json".count))
        let metaData = try archive.contents(of: metaName)

        // The version first: another version's fields may not decode.
        let version = try decode(Version.self, from: metaData).version ?? 1
        guard version == 2 || version == 3 else { throw SplatReadError.unsupportedFormat("SOG version \(version)") }
        let meta = try decode(Meta.self, from: metaData)

        guard meta.count >= 0 else { throw SplatReadError.malformedHeader("SOG with \(meta.count) splats") }
        guard meta.count <= maxPoints else { throw SplatReadError.unsupportedFormat("SOG with \(meta.count) splats") }
        guard meta.means.mins.count == 3, meta.means.maxs.count == 3 else { throw SplatReadError.malformedHeader("SOG means need 3 mins and maxs") }
        let scales = try codebook(meta.scales.codebook).map { exp($0) }
        let colors = try codebook(meta.sh0.codebook).map { 0.5 + shC0 * $0 }

        func image(_ files: [String], _ index: Int = 0, pixels: Int = meta.count) throws -> Pixels
        {
            guard index < files.count else { throw SplatReadError.malformedHeader("SOG is missing an image's name") }
            let image = try Pixels(archive.contents(of: folder + files[index]), name: files[index])
            guard image.width * image.height >= pixels else { throw SplatReadError.malformedHeader("\(files[index]) is smaller than its splats") }
            return image
        }

        let bands = meta.shN?.bands ?? 0
        guard (0...4).contains(bands) else { throw SplatReadError.unsupportedFormat("SOG with \(bands) SH bands") }
        var scene = SplatScene(count: meta.count, shDegree: min(bands, 3), antialiased: meta.model == "antialiased")

        // Each attribute's images go before the next one's are decoded.
        try autoreleasepool
        {
            let low = try image(meta.means.files, 0), high = try image(meta.means.files, 1)
            for i in 0..<meta.count
            {
                for c in 0..<3
                {
                    let fraction = Float(Int(high[i, c]) << 8 | Int(low[i, c])) / 65535
                    let n = meta.means.mins[c] + (meta.means.maxs[c] - meta.means.mins[c]) * fraction
                    scene.positions[i * 3 + c] = n < 0 ? -expm1(-n) : expm1(n)
                }
            }
        }
        try autoreleasepool
        {
            let bytes = try image(meta.scales.files)
            for i in 0..<meta.count
            {
                for c in 0..<3 { scene.scales[i * 3 + c] = scales[Int(bytes[i, c])] }
            }
        }
        try autoreleasepool
        {
            let bytes = try image(meta.quats.files)
            for i in 0..<meta.count
            {
                let pixel = SIMD4(bytes[i, 0], bytes[i, 1], bytes[i, 2], bytes[i, 3])
                let q = version == 2 ? smallestThree(pixel) : exponentialMap(pixel)
                for c in 0..<4 { scene.rotations[i * 4 + c] = q[c] }
            }
        }
        try autoreleasepool
        {
            let bytes = try image(meta.sh0.files)
            for i in 0..<meta.count
            {
                for c in 0..<3 { scene.colors[i * 4 + c] = colors[Int(bytes[i, c])] }
                let opacity = Float(bytes[i, 3])
                scene.colors[i * 4 + 3] = version == 2 ? opacity / 255 : min((opacity / 204) * (opacity / 204), 1)
            }
        }
        if let shN = meta.shN, bands > 0
        {
            try autoreleasepool
            {
                try readHarmonics(shN, version: version, into: &scene, image: { try image(shN.files, $0, pixels: $1) })
            }
        }
        return scene
    }

    /// The palette holds 64 entries a row, each entry its coefficients side by side.
    private static func readHarmonics(_ shN: Meta.Harmonics, version: Int, into scene: inout SplatScene,
                                      image: (_ index: Int, _ pixels: Int) throws -> Pixels) throws
    {
        let values = try codebook(shN.codebook).map { halfBits($0) }
        let stored = SplatScene.shCoefficients(forDegree: shN.bands)
        let kept = scene.shCoefficients
        let palette = try image(0, 0), labels = try image(1, scene.count)
        guard shN.count >= 0, palette.width >= 64 * stored, shN.count <= palette.height * 64 else
        {
            throw SplatReadError.malformedHeader("SOG's SH palette is smaller than its count")
        }

        for i in 0..<scene.count
        {
            let label = Int(labels[i, 0]) | Int(labels[i, 1]) << 8 | (version == 2 ? 0 : Int(labels[i, 2]) << 16)
            guard label < shN.count else { throw SplatReadError.malformedHeader("SOG's SH label \(label) is past its palette") }
            let entry = (label / 64) * palette.width + (label % 64) * stored
            for k in 0..<kept
            {
                for c in 0..<3 { scene.shRest[(i * kept + k) * 3 + c] = values[Int(palette[entry + k, c])] }
            }
        }
    }

    /// Version 2's rotation, as x, y, z, w: three of w, x, y, z in red, green and blue, over
    /// ±1/√2. Alpha, less 252, names the one left out, which is what's left of unit length.
    private static func smallestThree(_ pixel: SIMD4<UInt8>) -> SIMD4<Float>
    {
        guard pixel.w >= 252 else { return [0, 0, 0, 1] }
        let omitted = Int(pixel.w) - 252
        var wxyz = SIMD4<Float>(repeating: 0)
        var next = 0
        for i in 0..<4 where i != omitted
        {
            wxyz[i] = (Float(pixel[next]) / 255 - 0.5) * Float(2).squareRoot()
            next += 1
        }
        wxyz[omitted] = max(0, 1 - simd_length_squared(wxyz)).squareRoot()
        wxyz = simd_normalize(wxyz)
        return [wxyz.y, wxyz.z, wxyz.w, wxyz.x]
    }

    /// Version 3's rotation, as x, y, z, w: the axis times the half angle, over ±π/2.
    private static func exponentialMap(_ pixel: SIMD4<UInt8>) -> SIMD4<Float>
    {
        let p = (SIMD3(Float(pixel.x), Float(pixel.y), Float(pixel.z)) - 128) / 127
        let length = simd_length(p)
        guard length > 0 else { return [0, 0, 0, 1] }
        let halfAngle = Float.pi / 2 * length
        return SIMD4(p * (sin(halfAngle) / length), cos(halfAngle))
    }

    private static func codebook(_ values: [Float]) throws -> [Float]
    {
        guard values.count >= 256 else { throw SplatReadError.malformedHeader("SOG codebook of \(values.count), not 256") }
        return values
    }

    private static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T
    {
        do { return try JSONDecoder().decode(type, from: data) }
        catch { throw SplatReadError.malformedHeader("SOG meta.json: \(error)") }
    }
}

/// An image's bytes exactly as stored: no color conversion and no premultiplying, since they are
/// data, not color.
private struct Pixels
{
    let width: Int
    let height: Int
    private let data: Data
    private let bytesPerRow: Int
    private let bytesPerPixel: Int

    init(_ file: Data, name: String) throws
    {
        // ImageIO wants contiguous data of its own, not a slice of the archive.
        guard let source = CGImageSourceCreateWithData(Data(file) as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary),
              let data = image.dataProvider?.data as Data? else
        {
            throw SplatReadError.malformedHeader("could not decode \(name)")
        }

        // Red first and straight alpha, which is how ImageIO decodes WebP. Anything else can't be
        // taken back to the stored bytes exactly.
        let redFirst = [.last, .noneSkipLast, .none].contains(image.alphaInfo)
            && [.orderDefault, .order32Big].contains(image.byteOrderInfo)
        bytesPerPixel = image.bitsPerPixel / 8
        guard redFirst, image.bitsPerComponent == 8, bytesPerPixel == 3 || bytesPerPixel == 4 else
        {
            throw SplatReadError.unsupportedFormat("\(name) is not 8-bit RGB or RGBA")
        }
        width = image.width
        height = image.height
        bytesPerRow = image.bytesPerRow
        guard data.count >= (height - 1) * bytesPerRow + width * bytesPerPixel else { throw SplatReadError.unexpectedEndOfFile }
        self.data = data
    }

    /// Channel `c` of pixel `i`, counted row by row. An image without alpha reads 255 there.
    @inline(__always) subscript(i: Int, c: Int) -> UInt8
    {
        guard c < bytesPerPixel else { return 255 }
        return data[data.startIndex + (i / width) * bytesPerRow + (i % width) * bytesPerPixel + c]
    }
}
