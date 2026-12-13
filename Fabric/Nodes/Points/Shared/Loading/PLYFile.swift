//
//  PLYFile.swift
//  Fabric
//

import Foundation

/// A .ply file's `vertex` element: its header, and each vertex's values. ASCII, binary
/// little-endian and binary big-endian. Elements after the vertices (a mesh's faces) are ignored;
/// in a binary file, an element with a list property may not come before them, since its size
/// isn't known without reading it.
struct PLYFile
{
    enum Format: Equatable
    {
        case ascii, binaryLittleEndian, binaryBigEndian
    }

    enum ScalarType: Equatable
    {
        case int8, uint8, int16, uint16, int32, uint32, float32, float64

        init?(_ name: String)
        {
            switch name
            {
            case "char", "int8": self = .int8
            case "uchar", "uint8": self = .uint8
            case "short", "int16": self = .int16
            case "ushort", "uint16": self = .uint16
            case "int", "int32": self = .int32
            case "uint", "uint32": self = .uint32
            case "float", "float32": self = .float32
            case "double", "float64": self = .float64
            default: return nil
            }
        }

        var size: Int
        {
            switch self
            {
            case .int8, .uint8: return 1
            case .int16, .uint16: return 2
            case .int32, .uint32, .float32: return 4
            case .float64: return 8
            }
        }

        /// The value at `pointer`, unaligned, in the given byte order, as a Float.
        @inline(__always) func read(_ pointer: UnsafeRawPointer, bigEndian: Bool) -> Float
        {
            switch self
            {
            case .int8: return Float(pointer.loadUnaligned(as: Int8.self))
            case .uint8: return Float(pointer.loadUnaligned(as: UInt8.self))
            case .int16:
                let raw = pointer.loadUnaligned(as: Int16.self)
                return Float(bigEndian ? Int16(bigEndian: raw) : Int16(littleEndian: raw))
            case .uint16:
                let raw = pointer.loadUnaligned(as: UInt16.self)
                return Float(bigEndian ? UInt16(bigEndian: raw) : UInt16(littleEndian: raw))
            case .int32:
                let raw = pointer.loadUnaligned(as: Int32.self)
                return Float(bigEndian ? Int32(bigEndian: raw) : Int32(littleEndian: raw))
            case .uint32:
                let raw = pointer.loadUnaligned(as: UInt32.self)
                return Float(bigEndian ? UInt32(bigEndian: raw) : UInt32(littleEndian: raw))
            case .float32:
                let raw = pointer.loadUnaligned(as: UInt32.self)
                return Float(bitPattern: bigEndian ? UInt32(bigEndian: raw) : UInt32(littleEndian: raw))
            case .float64:
                let raw = pointer.loadUnaligned(as: UInt64.self)
                return Float(Double(bitPattern: bigEndian ? UInt64(bigEndian: raw) : UInt64(littleEndian: raw)))
            }
        }
    }

    let format: Format
    let vertexCount: Int
    /// The vertex element's properties, by name.
    let properties: [String: PLYProperty]
    /// Every element's name, in file order.
    let elementNames: [String]

    private let data: Data
    /// Binary: the byte offset of the first vertex. ASCII: the byte offset of the first body line.
    private let bodyOffset: Int
    /// ASCII: how many body lines (other elements' records) come before the vertices.
    private let linesBeforeVertices: Int
    private let vertexStride: Int
    private let propertyCount: Int

    init(data: Data) throws
    {
        guard let endRange = data.range(of: Data("end_header".utf8)) else
        {
            throw SplatReadError.malformedHeader("no end_header")
        }
        // The body starts after the newline that ends the end_header line.
        var bodyStart = endRange.upperBound
        while bodyStart < data.endIndex, data[bodyStart] != 0x0A { bodyStart += 1 }
        bodyStart += 1

        guard let text = String(data: data[data.startIndex..<endRange.lowerBound], encoding: .ascii) else
        {
            throw SplatReadError.malformedHeader("header isn't ASCII")
        }

        var lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        guard lines.first == "ply" else { throw SplatReadError.malformedHeader("missing 'ply' magic") }
        lines.removeFirst()

        struct Element
        {
            let name: String
            let count: Int
            var properties: [PLYProperty] = []
            var stride = 0
            var hasList = false
        }

        var format: Format?
        var elements: [Element] = []
        for line in lines
        {
            let words = line.split(separator: " ").map(String.init)
            guard let keyword = words.first else { continue }
            switch keyword
            {
            case "format":
                guard words.count >= 2 else { throw SplatReadError.malformedHeader(line) }
                switch words[1]
                {
                case "ascii": format = .ascii
                case "binary_little_endian": format = .binaryLittleEndian
                case "binary_big_endian": format = .binaryBigEndian
                default: throw SplatReadError.unsupportedFormat("PLY format '\(words[1])'")
                }
            case "element":
                guard words.count >= 3, let count = Int(words[2]), count >= 0 else { throw SplatReadError.malformedHeader(line) }
                elements.append(Element(name: words[1], count: count))
            case "property":
                guard !elements.isEmpty, words.count >= 3 else { throw SplatReadError.malformedHeader(line) }
                let last = elements.count - 1
                if words[1] == "list"
                {
                    elements[last].hasList = true
                    continue
                }
                guard let type = ScalarType(words[1]) else { throw SplatReadError.malformedHeader("unknown type in '\(line)'") }
                elements[last].properties.append(PLYProperty(name: words[2], type: type, offset: elements[last].stride,
                                                             index: elements[last].properties.count))
                elements[last].stride += type.size
            default:
                continue
            }
        }
        guard let format else { throw SplatReadError.malformedHeader("no format line") }

        let body = bodyStart - data.startIndex
        var offset = body
        var linesBefore = 0
        var vertexElement: Element?
        for element in elements
        {
            if element.name == "vertex" { vertexElement = element; break }
            if format == .ascii
            {
                // One line per record, lists included.
                linesBefore += element.count
                continue
            }
            guard !element.hasList || element.count == 0 else
            {
                throw SplatReadError.unsupportedFormat("a list element precedes the vertices")
            }
            // Checked: a malformed header's counts must throw, not trap.
            let (size, sizeOverflow) = element.count.multipliedReportingOverflow(by: element.stride)
            let (next, offsetOverflow) = offset.addingReportingOverflow(size)
            guard !sizeOverflow, !offsetOverflow, next <= data.count else { throw SplatReadError.unexpectedEndOfFile }
            offset = next
        }
        guard let vertex = vertexElement else { throw SplatReadError.missingProperty("vertex") }
        guard !vertex.hasList else { throw SplatReadError.unsupportedFormat("vertex element has a list property") }

        if format == .ascii
        {
            // Every vertex takes at least a byte: a larger count is a broken header, and readers
            // allocate by it.
            guard vertex.count <= data.count - offset else { throw SplatReadError.unexpectedEndOfFile }
        }
        else
        {
            let (vertexBytes, overflow) = vertex.count.multipliedReportingOverflow(by: vertex.stride)
            guard !overflow, vertex.stride > 0, offset <= data.count, data.count - offset >= vertexBytes else
            {
                throw SplatReadError.unexpectedEndOfFile
            }
        }

        self.format = format
        self.vertexCount = vertex.count
        self.properties = Dictionary(vertex.properties.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        self.elementNames = elements.map(\.name)
        self.data = data
        self.bodyOffset = offset
        self.linesBeforeVertices = linesBefore
        self.vertexStride = vertex.stride
        self.propertyCount = vertex.properties.count
    }

    /// Calls `body` for each vertex in file order. Throws `unexpectedEndOfFile` when an ASCII file
    /// has fewer vertex lines than its header says, and `malformedHeader` for a line that isn't
    /// numbers or has too few of them.
    func forEachVertex(_ body: (_ index: Int, _ record: PLYRecord) throws -> Void) throws
    {
        try data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            switch format
            {
            case .binaryLittleEndian, .binaryBigEndian:
                let base = raw.baseAddress! + bodyOffset
                let bigEndian = format == .binaryBigEndian
                for i in 0..<vertexCount
                {
                    try body(i, PLYRecord(pointer: base + i * vertexStride, bigEndian: bigEndian, values: nil))
                }

            case .ascii:
                var values: [Float] = []
                values.reserveCapacity(propertyCount)
                var skipped = 0
                var index = 0
                var failure: Error?
                try TextNumbers.forEachLine(raw, from: bodyOffset) { line, _ in
                    guard index < vertexCount else { return false }
                    if TextNumbers.isBlank(line) { return true }
                    if skipped < linesBeforeVertices { skipped += 1; return true }
                    guard TextNumbers.parse(line, into: &values), values.count >= propertyCount else
                    {
                        failure = SplatReadError.malformedHeader("vertex \(index) isn't \(propertyCount) numbers")
                        return false
                    }
                    try values.withUnsafeBufferPointer { try body(index, PLYRecord(pointer: nil, bigEndian: false, values: $0)) }
                    index += 1
                    return true
                }
                if let failure { throw failure }
                guard index == vertexCount else { throw SplatReadError.unexpectedEndOfFile }
            }
        }
    }
}

struct PLYProperty: Equatable
{
    let name: String
    let type: PLYFile.ScalarType
    /// Binary: the byte offset in the vertex record.
    let offset: Int
    /// ASCII: the position among the vertex's values.
    let index: Int
}

/// One vertex's values: read a property with `record(property)`.
struct PLYRecord
{
    fileprivate let pointer: UnsafeRawPointer?
    fileprivate let bigEndian: Bool
    fileprivate let values: UnsafeBufferPointer<Float>?

    @inline(__always) func callAsFunction(_ property: PLYProperty) -> Float
    {
        if let pointer { return property.type.read(pointer + property.offset, bigEndian: bigEndian) }
        return values![property.index]
    }
}
