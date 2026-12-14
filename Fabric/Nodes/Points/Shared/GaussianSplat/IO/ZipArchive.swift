//
//  ZipArchive.swift
//  Fabric
//

import Foundation

/// A ZIP archive held in memory, read by its central directory: entries stored or deflated, with
/// no encryption and no ZIP64 (so under 4 GB and 65,535 entries).
struct ZipArchive
{
    private struct Entry
    {
        let method: Int
        let compressedSize: Int
        let size: Int
        let headerOffset: Int
    }

    private let data: Data
    private let entries: [String: Entry]

    var names: [String] { Array(entries.keys) }

    init(_ data: Data) throws
    {
        self.data = data
        let end = try Self.endRecord(in: data)
        let entryCount = try Self.integer(in: data, at: end + 10, bytes: 2)
        let directoryOffset = try Self.integer(in: data, at: end + 16, bytes: 4)
        guard entryCount != 0xFFFF, directoryOffset != 0xFFFF_FFFF else
        {
            throw SplatReadError.unsupportedFormat("ZIP64 archive")
        }

        var entries: [String: Entry] = [:]
        var offset = directoryOffset
        for _ in 0..<entryCount
        {
            guard try Self.integer(in: data, at: offset, bytes: 4) == 0x0201_4B50 else
            {
                throw SplatReadError.malformedHeader("bad ZIP directory")
            }
            let flags = try Self.integer(in: data, at: offset + 8, bytes: 2)
            guard flags & 1 == 0 else { throw SplatReadError.unsupportedFormat("encrypted ZIP") }

            let nameLength = try Self.integer(in: data, at: offset + 28, bytes: 2)
            let extraLength = try Self.integer(in: data, at: offset + 30, bytes: 2)
            let commentLength = try Self.integer(in: data, at: offset + 32, bytes: 2)
            let name = String(decoding: try Self.bytes(in: data, at: offset + 46, count: nameLength), as: UTF8.self)
            entries[name] = Entry(method: try Self.integer(in: data, at: offset + 10, bytes: 2),
                                  compressedSize: try Self.integer(in: data, at: offset + 20, bytes: 4),
                                  size: try Self.integer(in: data, at: offset + 24, bytes: 4),
                                  headerOffset: try Self.integer(in: data, at: offset + 42, bytes: 4))
            offset += 46 + nameLength + extraLength + commentLength
        }
        self.entries = entries
    }

    func contents(of name: String) throws -> Data
    {
        guard let entry = entries[name] else { throw SplatReadError.malformedHeader("no \(name) in the archive") }
        guard try Self.integer(in: data, at: entry.headerOffset, bytes: 4) == 0x0403_4B50 else
        {
            throw SplatReadError.malformedHeader("bad ZIP entry \(name)")
        }
        // The entry's own header may have a different extra field from the directory's.
        let nameLength = try Self.integer(in: data, at: entry.headerOffset + 26, bytes: 2)
        let extraLength = try Self.integer(in: data, at: entry.headerOffset + 28, bytes: 2)
        let stored = try Self.bytes(in: data, at: entry.headerOffset + 30 + nameLength + extraLength, count: entry.compressedSize)

        let contents: Data
        switch entry.method
        {
        case 0: contents = stored
        case 8: contents = try Gzip.inflate(stored, expectedSize: entry.size)
        default: throw SplatReadError.unsupportedFormat("ZIP compression method \(entry.method)")
        }
        guard contents.count == entry.size else { throw SplatReadError.decompressionFailed }
        return contents
    }

    /// Where the end-of-directory record starts: the last 22 bytes, or before a comment.
    private static func endRecord(in data: Data) throws -> Int
    {
        let last = data.count - 22
        guard last >= 0 else { throw SplatReadError.unexpectedEndOfFile }
        for offset in stride(from: last, through: max(0, last - 0xFFFF), by: -1)
        where try integer(in: data, at: offset, bytes: 4) == 0x0605_4B50
        {
            return offset
        }
        throw SplatReadError.malformedHeader("not a ZIP archive")
    }

    private static func bytes(in data: Data, at offset: Int, count: Int) throws -> Data
    {
        guard offset >= 0, count >= 0, offset + count <= data.count else { throw SplatReadError.unexpectedEndOfFile }
        let start = data.startIndex + offset
        return data[start..<(start + count)]
    }

    /// A little-endian unsigned integer.
    private static func integer(in data: Data, at offset: Int, bytes count: Int) throws -> Int
    {
        try bytes(in: data, at: offset, count: count).reversed().reduce(0) { $0 << 8 | Int($1) }
    }
}
