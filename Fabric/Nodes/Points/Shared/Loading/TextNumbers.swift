//
//  TextNumbers.swift
//  Fabric
//

import Foundation

/// Fast line and number scanning for text point formats (ASCII PLY, XYZ/PTS, ASCII PCD), straight
/// over the file's bytes: no `String` per line, no `Scanner`.
enum TextNumbers
{
    /// Calls `body` with each line of `bytes` from `offset` on, without its `\n` or `\r\n`, and the
    /// line's 1-based number counted from `offset`. `body` returns false to stop.
    static func forEachLine(_ bytes: UnsafeRawBufferPointer, from offset: Int,
                            _ body: (_ line: UnsafeRawBufferPointer, _ number: Int) throws -> Bool) rethrows
    {
        guard let base = bytes.baseAddress, offset < bytes.count else { return }
        var start = offset
        var number = 1
        while start < bytes.count
        {
            let remaining = bytes.count - start
            let end: Int
            if let newline = memchr(base + start, 0x0A, remaining)
            {
                end = start + (UnsafeRawPointer(newline) - (base + start))
            }
            else
            {
                end = bytes.count
            }
            var lineEnd = end
            if lineEnd > start, bytes[lineEnd - 1] == 0x0D { lineEnd -= 1 }
            guard try body(UnsafeRawBufferPointer(rebasing: bytes[start..<lineEnd]), number) else { return }
            start = end + 1
            number += 1
        }
    }

    @inline(__always) static func isSeparator(_ byte: UInt8) -> Bool
    {
        byte == 0x20 || byte == 0x09 || byte == 0x2C || byte == 0x0D
    }

    /// Replaces `values` with the numbers in `line`, separated by spaces, tabs or commas. False,
    /// with `values` partly filled, when a token isn't a number.
    static func parse(_ line: UnsafeRawBufferPointer, into values: inout [Float]) -> Bool
    {
        parse(line, into: &values) { strtof($0, $1) }
    }

    /// As `parse(_:into:)`, in double precision: for integers past Float's 24 bits, such as packed
    /// 32-bit colors.
    static func parse(_ line: UnsafeRawBufferPointer, into values: inout [Double]) -> Bool
    {
        parse(line, into: &values) { strtod($0, $1) }
    }

    private static func parse<T>(_ line: UnsafeRawBufferPointer, into values: inout [T],
                                 convert: (UnsafePointer<CChar>, UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> T) -> Bool
    {
        values.removeAll(keepingCapacity: true)
        var index = 0
        let count = line.count
        // Token copy, NUL-terminated for strtof. Longer tokens aren't numbers anyone writes.
        return withUnsafeTemporaryAllocation(of: CChar.self, capacity: 64) { token in
            while index < count
            {
                while index < count, isSeparator(line[index]) { index += 1 }
                guard index < count else { break }
                let start = index
                while index < count, !isSeparator(line[index]) { index += 1 }
                let length = index - start
                guard length < 64 else { return false }
                for i in 0..<length { token[i] = CChar(bitPattern: line[start + i]) }
                token[length] = 0
                var end: UnsafeMutablePointer<CChar>?
                let value = convert(token.baseAddress!, &end)
                guard let end, end == token.baseAddress! + length else { return false }
                values.append(value)
            }
            return true
        }
    }

    /// True when `line` has nothing but separators.
    static func isBlank(_ line: UnsafeRawBufferPointer) -> Bool
    {
        line.allSatisfy(isSeparator)
    }
}
