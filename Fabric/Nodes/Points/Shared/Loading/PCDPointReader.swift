//
//  PCDPointReader.swift
//  Fabric
//

import Foundation

/// Reads Point Cloud Library .pcd files: `DATA ascii`, `binary` (interleaved records) and
/// `binary_compressed` (LZF over field-major data: every point's first field, then every point's
/// second, and so on). Fields read:
///
/// - `x y z` (required)
/// - `normal_x normal_y normal_z`
/// - `intensity`
/// - `rgb`: a float32 (or uint32) whose bits are 0x00RRGGBB; `rgba`: a uint32 0xAARRGGBB
///
/// Other fields are skipped. Points with a NaN coordinate (the holes of an organized cloud) are
/// dropped. `VIEWPOINT` is ignored: points are read in the frame they're stored in.
enum PCDPointReader
{
    private struct Field
    {
        let name: String
        let size: Int
        let type: UInt8   // F, U or I
        let count: Int
        /// Bytes before this field in an interleaved record.
        let recordOffset: Int
        /// Values before this field in an ASCII line.
        let valueOffset: Int

        /// The scalar at `pointer`, little-endian, as a Double.
        func read(_ pointer: UnsafeRawPointer) -> Double
        {
            switch (type, size)
            {
            case (0x46, 4): return Double(Float(bitPattern: UInt32(littleEndian: pointer.loadUnaligned(as: UInt32.self))))
            case (0x46, 8): return Double(bitPattern: UInt64(littleEndian: pointer.loadUnaligned(as: UInt64.self)))
            case (0x55, 1): return Double(pointer.loadUnaligned(as: UInt8.self))
            case (0x55, 2): return Double(UInt16(littleEndian: pointer.loadUnaligned(as: UInt16.self)))
            case (0x55, 4): return Double(UInt32(littleEndian: pointer.loadUnaligned(as: UInt32.self)))
            case (0x55, 8): return Double(UInt64(littleEndian: pointer.loadUnaligned(as: UInt64.self)))
            case (0x49, 1): return Double(pointer.loadUnaligned(as: Int8.self))
            case (0x49, 2): return Double(Int16(littleEndian: pointer.loadUnaligned(as: Int16.self)))
            case (0x49, 4): return Double(Int32(littleEndian: pointer.loadUnaligned(as: Int32.self)))
            case (0x49, 8): return Double(Int64(littleEndian: pointer.loadUnaligned(as: Int64.self)))
            default: return 0
            }
        }

        /// A packed color field's 32 bits, straight from storage: an opaque PCL color's float bits
        /// are a NaN, which a trip through Double would change.
        func bits(_ pointer: UnsafeRawPointer) -> UInt32
        {
            if size == 4 { return UInt32(littleEndian: pointer.loadUnaligned(as: UInt32.self)) }
            return UInt32(truncatingIfNeeded: Int64(read(pointer)))
        }

        /// A packed color field's 32 bits from ASCII text. PCL ≥ 1.8 writes an F rgb as the integer
        /// of its bits (opaque colors would print as nan); older files print the float, whose
        /// packed 0x00RRGGBB bits make a tiny non-integer.
        func bits(text value: Double) -> UInt32
        {
            if value >= 1, value <= Double(UInt32.max), value.rounded() == value { return UInt32(value) }
            if type == 0x46 && size == 4 { return Float(value).bitPattern }
            return UInt32(truncatingIfNeeded: Int64(value))
        }
    }

    private enum Encoding { case ascii, binary, binaryCompressed }

    static func read(_ data: Data) throws -> PointCloud
    {
        try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var names: [String] = [], sizes: [Int] = [], types: [UInt8] = [], counts: [Int] = []
            var width = 0, height = 1
            var points: Int?
            var encoding: Encoding?
            var bodyOffset = bytes.count

            try TextNumbers.forEachLine(bytes, from: 0) { line, _ in
                guard let text = String(bytes: line, encoding: .ascii) else
                {
                    throw SplatReadError.malformedHeader("PCD header isn't ASCII")
                }
                let words = text.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
                guard let keyword = words.first, !keyword.hasPrefix("#") else { return true }
                let rest = Array(words.dropFirst())
                func ints() throws -> [Int]
                {
                    try rest.map { guard let v = Int($0), v >= 0 else { throw SplatReadError.malformedHeader(text) }; return v }
                }
                switch keyword.uppercased()
                {
                case "FIELDS", "COLUMNS": names = rest
                case "SIZE": sizes = try ints()
                case "TYPE": types = rest.map { $0.utf8.first ?? 0 }
                case "COUNT": counts = try ints()
                case "WIDTH": width = try ints().first ?? 0
                case "HEIGHT": height = try ints().first ?? 1
                case "POINTS": points = try ints().first
                case "DATA":
                    switch rest.first?.lowercased()
                    {
                    case "ascii": encoding = .ascii
                    case "binary": encoding = .binary
                    case "binary_compressed": encoding = .binaryCompressed
                    default: throw SplatReadError.unsupportedFormat("PCD data '\(rest.first ?? "")'")
                    }
                    // The body starts after this line's newline.
                    let lineStart = line.baseAddress.map { $0 - bytes.baseAddress! } ?? 0
                    var end = lineStart + line.count
                    while end < bytes.count, bytes[end] != 0x0A { end += 1 }
                    bodyOffset = min(end + 1, bytes.count)
                    return false
                default: break
                }
                return true
            }

            guard let encoding else { throw SplatReadError.malformedHeader("no DATA line") }
            if counts.isEmpty { counts = Array(repeating: 1, count: names.count) }
            guard !names.isEmpty, sizes.count == names.count, types.count == names.count, counts.count == names.count else
            {
                throw SplatReadError.malformedHeader("FIELDS, SIZE, TYPE and COUNT differ in length")
            }
            let (product, productOverflow) = width.multipliedReportingOverflow(by: height)
            let count = points ?? product
            guard !productOverflow || points != nil else { throw SplatReadError.malformedHeader("WIDTH × HEIGHT") }

            var fields: [Field] = []
            var recordSize = 0, valueCount = 0
            for i in 0..<names.count
            {
                guard [1, 2, 4, 8].contains(sizes[i]), [0x46, 0x55, 0x49].contains(types[i]), counts[i] >= 1 else
                {
                    throw SplatReadError.malformedHeader("PCD field '\(names[i])' has type \(sizes[i]) \(types[i])")
                }
                fields.append(Field(name: names[i], size: sizes[i], type: types[i], count: counts[i],
                                    recordOffset: recordSize, valueOffset: valueCount))
                let (bytes, overflow) = sizes[i].multipliedReportingOverflow(by: counts[i])
                guard !overflow else { throw SplatReadError.malformedHeader("PCD field size") }
                recordSize += bytes
                valueCount += counts[i]
            }
            func field(_ name: String) -> Field? { fields.first { $0.name == name } }
            guard let fx = field("x"), let fy = field("y"), let fz = field("z") else { throw SplatReadError.missingProperty("x/y/z") }
            let normal = [field("normal_x"), field("normal_y"), field("normal_z")].compactMap { $0 }
            let fNormal = normal.count == 3 ? normal : nil
            let fIntensity = field("intensity")
            let fRGBA = field("rgba")
            let fRGB = fRGBA == nil ? field("rgb") : nil

            // Every value is read through `value(field, point)`, and a packed color's bits through
            // `colorBits(field, point)`, whatever the encoding.
            let value: (Field, Int) -> Double
            let colorBits: (Field, Int) -> UInt32
            var asciiRows: [Double] = []
            var decompressed: UnsafeMutableRawBufferPointer?
            defer { decompressed?.deallocate() }

            switch encoding
            {
            case .ascii:
                // Every point takes at least a byte: a larger count is a broken header, not an allocation.
                let (values, overflow) = count.multipliedReportingOverflow(by: valueCount)
                guard !overflow, count <= bytes.count - bodyOffset else { throw SplatReadError.unexpectedEndOfFile }
                asciiRows.reserveCapacity(values)
                var row: [Double] = []
                var read = 0
                var failure: Error?
                TextNumbers.forEachLine(bytes, from: bodyOffset) { line, number in
                    guard read < count else { return false }
                    if TextNumbers.isBlank(line) { return true }
                    guard TextNumbers.parse(line, into: &row), row.count >= valueCount else
                    {
                        failure = SplatReadError.malformedRow(number)
                        return false
                    }
                    asciiRows.append(contentsOf: row[0..<valueCount])
                    read += 1
                    return true
                }
                if let failure { throw failure }
                guard read == count else { throw SplatReadError.unexpectedEndOfFile }
                value = { field, i in asciiRows[i * valueCount + field.valueOffset] }
                colorBits = { field, i in field.bits(text: asciiRows[i * valueCount + field.valueOffset]) }

            case .binary:
                let (total, overflow) = count.multipliedReportingOverflow(by: recordSize)
                guard !overflow, bytes.count - bodyOffset >= total else { throw SplatReadError.unexpectedEndOfFile }
                let body = bytes.baseAddress! + bodyOffset
                value = { field, i in field.read(body + i * recordSize + field.recordOffset) }
                colorBits = { field, i in field.bits(body + i * recordSize + field.recordOffset) }

            case .binaryCompressed:
                guard bytes.count - bodyOffset >= 8 else { throw SplatReadError.unexpectedEndOfFile }
                let compressedSize = Int(UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: bodyOffset, as: UInt32.self)))
                let uncompressedSize = Int(UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: bodyOffset + 4, as: UInt32.self)))
                let (total, overflow) = count.multipliedReportingOverflow(by: recordSize)
                guard !overflow, uncompressedSize == total else
                {
                    throw SplatReadError.malformedHeader("PCD compressed size \(uncompressedSize) isn't \(count) points")
                }
                guard bytes.count - bodyOffset - 8 >= compressedSize else { throw SplatReadError.unexpectedEndOfFile }
                let output = UnsafeMutableRawBufferPointer.allocate(byteCount: max(uncompressedSize, 1), alignment: 8)
                decompressed = output
                let input = UnsafeRawBufferPointer(rebasing: bytes[(bodyOffset + 8)..<(bodyOffset + 8 + compressedSize)])
                let written = try LZF.decompress(input, into: UnsafeMutableRawBufferPointer(rebasing: output[0..<uncompressedSize]))
                guard written == uncompressedSize else { throw SplatReadError.decompressionFailed }
                let base = UnsafeRawPointer(output.baseAddress!)
                // Field-major: a field's column starts after every point's earlier fields.
                value = { field, i in field.read(base + count * field.recordOffset + i * field.size * field.count) }
                colorBits = { field, i in field.bits(base + count * field.recordOffset + i * field.size * field.count) }
            }

            var cloud = PointCloud(count: 0, positions: [],
                                   colors: fRGB != nil || fRGBA != nil ? [] : nil,
                                   normals: fNormal != nil ? [] : nil,
                                   intensities: fIntensity != nil ? [] : nil)
            cloud.positions.reserveCapacity(count * 3)
            for i in 0..<count
            {
                let x = Float(value(fx, i)), y = Float(value(fy, i)), z = Float(value(fz, i))
                guard !x.isNaN, !y.isNaN, !z.isNaN else { continue }
                cloud.positions += [x, y, z]
                if let fNormal { cloud.normals! += fNormal.map { Float(value($0, i)) } }
                if let fIntensity { cloud.intensities!.append(Float(value(fIntensity, i))) }
                if let color = fRGBA ?? fRGB
                {
                    let bits = colorBits(color, i)
                    let alpha: Float = fRGBA != nil ? Float((bits >> 24) & 0xFF) / 255 : 1
                    cloud.colors! += [Float((bits >> 16) & 0xFF) / 255, Float((bits >> 8) & 0xFF) / 255,
                                      Float(bits & 0xFF) / 255, alpha]
                }
                cloud.count += 1
            }
            return cloud
        }
    }
}

/// LZF decompression (liblzf's format, as PCL's binary_compressed uses), written here so
/// Fabric needs no library for it.
enum LZF
{
    enum Failure: Error { case corrupt }

    /// Decompresses all of `input` into `output`; returns the bytes written. Throws on a read past
    /// the input, a write past the output, or a back-reference before the output's start.
    static func decompress(_ input: UnsafeRawBufferPointer, into output: UnsafeMutableRawBufferPointer) throws -> Int
    {
        var inIndex = 0
        var outIndex = 0
        let inEnd = input.count, outEnd = output.count

        while inIndex < inEnd
        {
            let control = Int(input[inIndex])
            inIndex += 1

            if control < 32
            {
                // A literal run of control + 1 bytes.
                let length = control + 1
                guard inIndex + length <= inEnd, outIndex + length <= outEnd else { throw Failure.corrupt }
                for k in 0..<length { output[outIndex + k] = input[inIndex + k] }
                inIndex += length
                outIndex += length
            }
            else
            {
                // A back-reference: length + 2 bytes, copied from earlier output.
                var length = control >> 5
                if length == 7
                {
                    guard inIndex < inEnd else { throw Failure.corrupt }
                    length += Int(input[inIndex])
                    inIndex += 1
                }
                guard inIndex < inEnd else { throw Failure.corrupt }
                let reference = outIndex - ((control & 0x1F) << 8) - Int(input[inIndex]) - 1
                inIndex += 1
                length += 2
                guard reference >= 0, outIndex + length <= outEnd else { throw Failure.corrupt }
                // One byte at a time: the ranges may overlap.
                for k in 0..<length { output[outIndex + k] = output[reference + k] }
                outIndex += length
            }
        }
        return outIndex
    }
}
