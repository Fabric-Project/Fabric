//
//  DMXFixtureLayout.swift
//  Fabric
//
//  A fixture's channel list, as typed into DMX Fixture's Layout:
//    "pan16, tilt16, dimmer, red, green, blue, fixed:255, skip"
//  Each name reads a control; "16" makes a coarse + fine pair; "fixed:N"
//  sends a constant 0–255; "skip" leaves a channel at 0.
//

import Foundation

public struct DMXFixtureLayout: Equatable, Sendable
{
    public enum Slot: Equatable, Sendable
    {
        /// A named control, as one channel or a coarse + fine pair.
        case control(name: String, sixteenBit: Bool)
        case fixed(UInt8)
        case skip
    }

    public let slots: [Slot]
    /// Entries that weren't understood, as typed.
    public let unknownEntries: [String]

    /// Colour names, read from the Color input.
    public static let colorNames: Set<String> = ["red", "green", "blue"]

    public init(text: String, knownControlNames: Set<String>)
    {
        var slots: [Slot] = []
        var unknownEntries: [String] = []

        let entries = text
            .split(whereSeparator: { $0 == "," || $0 == ";" || $0.isNewline })
            .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            .filter { !$0.isEmpty }

        for entry in entries
        {
            if entry == "skip" || entry == "-"
            {
                slots.append(.skip)
            }
            else if entry.hasPrefix("fixed:"), let value = Int(entry.dropFirst("fixed:".count))
            {
                slots.append(.fixed(UInt8(min(max(value, 0), 255))))
            }
            else
            {
                let sixteenBit = entry.hasSuffix("16")
                let name = sixteenBit ? String(entry.dropLast(2)) : entry
                if knownControlNames.contains(name) || Self.colorNames.contains(name)
                {
                    slots.append(.control(name: name, sixteenBit: sixteenBit))
                }
                else
                {
                    unknownEntries.append(entry)
                }
            }
        }

        self.slots = slots
        self.unknownEntries = unknownEntries
    }

    /// Channels the layout uses.
    public var channelCount: Int
    {
        self.slots.reduce(0) { count, slot in
            if case .control(_, true) = slot { return count + 2 }
            return count + 1
        }
    }

    /// Writes the channels (0–1 each) into `channels`, reusing its storage.
    /// A 16-bit value becomes a coarse and a fine channel, each n / 255, so
    /// DMX Output turns them back into exactly the two bytes.
    public func write(into channels: inout ContiguousArray<Float>, value: (String) -> Float)
    {
        channels.removeAll(keepingCapacity: true)
        for slot in self.slots
        {
            switch slot
            {
            case .skip:
                channels.append(0)
            case .fixed(let byte):
                channels.append(Float(byte) / 255)
            case .control(let name, let sixteenBit):
                let level = min(max(value(name), 0), 1)
                if sixteenBit
                {
                    let fullScale = Int((level * 65535).rounded())
                    channels.append(Float(fullScale >> 8) / 255)
                    channels.append(Float(fullScale & 0xFF) / 255)
                }
                else
                {
                    channels.append(level)
                }
            }
        }
    }

    /// "1-2 pan, 3-4 tilt, 5 dimmer…", for the node's status.
    public var channelMap: String
    {
        var address = 1
        var parts: [String] = []
        for slot in self.slots
        {
            switch slot
            {
            case .skip:
                parts.append("\(address) –")
                address += 1
            case .fixed(let byte):
                parts.append("\(address) =\(byte)")
                address += 1
            case .control(let name, let sixteenBit):
                parts.append(sixteenBit ? "\(address)-\(address + 1) \(name)" : "\(address) \(name)")
                address += sixteenBit ? 2 : 1
            }
        }
        return parts.joined(separator: ", ")
    }
}
