//
//  DMXPackets.swift
//  Fabric
//
//  Network DMX for one 512-channel universe:
//    Art-Net ArtDmx (Art-Net 4, UDP 6454)
//    sACN / E1.31 data packets (ANSI E1.31-2018, UDP 5568)
//  Packets are written into a buffer the caller keeps, so sending allocates
//  nothing once the buffer has grown to size.
//

import Foundation

public enum DMXProtocol: String, CaseIterable, Sendable
{
    case artNet = "Art-Net"
    case sACN = "sACN"

    public var port: UInt16 { self == .artNet ? 6454 : 5568 }
}

public enum DMXPackets
{
    public static let channelsPerUniverse = 512
    static let artNetIdentifier: [UInt8] = Array("Art-Net".utf8) + [0]
    static let acnPacketIdentifier: [UInt8] = [0x41, 0x53, 0x43, 0x2D, 0x45, 0x31, 0x2E, 0x31, 0x37, 0x00, 0x00, 0x00]

    /// Art-Net's 15-bit Port-Address from the Net:Sub-Net:Universe a desk shows.
    /// Universes past 15 carry into the Sub-Net, as spill-over universes do.
    public static func artNetPortAddress(net: Int, subNet: Int, universe: Int) -> Int
    {
        min((min(max(net, 0), 127) << 8) + (min(max(subNet, 0), 15) << 4) + max(universe, 0), 32767)
    }

    /// "Net:Sub-Net:Universe", as desks show a Port-Address.
    public static func artNetLabel(portAddress: Int) -> String
    {
        "\(portAddress >> 8):\((portAddress >> 4) & 0xF):\(portAddress & 0xF)"
    }

    // MARK: - Art-Net

    /// ArtDmx for `portAddress`. The data length is even and at least 2.
    public static func writeArtDmx(into packet: inout [UInt8], portAddress: Int, sequence: UInt8, channels: ArraySlice<UInt8>)
    {
        let channelCount = min(channels.count, Self.channelsPerUniverse)
        let length = max(2, channelCount + (channelCount % 2))

        packet.removeAll(keepingCapacity: true)
        packet.append(contentsOf: Self.artNetIdentifier)
        packet.append(contentsOf: [0x00, 0x50])                                  // OpDmx, little-endian
        packet.append(contentsOf: [0x00, 14])                                    // protocol version 14
        packet.append(contentsOf: [sequence, 0])                                 // Sequence, Physical
        packet.append(contentsOf: [UInt8(portAddress & 0xFF), UInt8((portAddress >> 8) & 0x7F)])   // SubUni, Net
        packet.append(contentsOf: [UInt8(length >> 8), UInt8(length & 0xFF)])    // Length, big-endian
        packet.append(contentsOf: channels.prefix(channelCount))
        packet.append(contentsOf: repeatElement(0, count: length - channelCount))
    }

    // MARK: - sACN / E1.31

    /// Identifies this sender to receivers; one per launch.
    static let componentIdentifier: [UInt8] = withUnsafeBytes(of: UUID().uuid) { Array($0) }

    /// A full 512-slot E1.31 data packet for `universe` (1–63999).
    public static func writeSACNData(into packet: inout [UInt8], universe: Int, sequence: UInt8, priority: Int,
                                     sourceName: String, channels: ArraySlice<UInt8>)
    {
        let slotCount = Self.channelsPerUniverse
        let total = 126 + slotCount

        func appendFlagsAndLength(from offset: Int)
        {
            let length = total - offset
            packet.append(contentsOf: [UInt8(0x70 | ((length >> 8) & 0x0F)), UInt8(length & 0xFF)])
        }

        packet.removeAll(keepingCapacity: true)

        // Root layer.
        packet.append(contentsOf: [0x00, 0x10, 0x00, 0x00])                      // preamble and postamble sizes
        packet.append(contentsOf: Self.acnPacketIdentifier)
        appendFlagsAndLength(from: 16)
        packet.append(contentsOf: [0x00, 0x00, 0x00, 0x04])                      // VECTOR_ROOT_E131_DATA
        packet.append(contentsOf: Self.componentIdentifier)

        // Framing layer.
        appendFlagsAndLength(from: 38)
        packet.append(contentsOf: [0x00, 0x00, 0x00, 0x02])                      // VECTOR_E131_DATA_PACKET
        let nameBytes = sourceName.utf8.prefix(63)
        packet.append(contentsOf: nameBytes)
        packet.append(contentsOf: repeatElement(0, count: 64 - nameBytes.count))
        packet.append(UInt8(min(max(priority, 0), 200)))
        packet.append(contentsOf: [0x00, 0x00])                                  // synchronization address
        packet.append(contentsOf: [sequence, 0x00])                              // sequence, options
        packet.append(contentsOf: [UInt8((universe >> 8) & 0xFF), UInt8(universe & 0xFF)])

        // DMP layer.
        appendFlagsAndLength(from: 115)
        packet.append(contentsOf: [0x02, 0xA1, 0x00, 0x00, 0x00, 0x01])          // set property, types, first address, increment
        packet.append(contentsOf: [UInt8(((slotCount + 1) >> 8) & 0xFF), UInt8((slotCount + 1) & 0xFF)])
        packet.append(0x00)                                                      // DMX start code
        let slots = channels.prefix(slotCount)
        packet.append(contentsOf: slots)
        packet.append(contentsOf: repeatElement(0, count: slotCount - slots.count))
    }

    /// sACN's multicast group for a universe: 239.255.high.low.
    public static func sACNMulticastAddress(universe: Int) -> String
    {
        "239.255.\((universe >> 8) & 0xFF).\(universe & 0xFF)"
    }
}
