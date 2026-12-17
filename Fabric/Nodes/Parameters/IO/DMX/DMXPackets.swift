//
//  DMXPackets.swift
//  Fabric
//
//  Network DMX wire formats, as pure functions so they can be tested
//  without a network:
//    Art-Net 4: ArtDmx (UDP 6454), ArtPoll / ArtPollReply
//    sACN / E1.31-2018: data packets (UDP 5568), with the Preview and
//    Stream_Terminated options
//  Writers fill a buffer the caller keeps (`removeAll(keepingCapacity:)`).
//

import Foundation

public enum DMXProtocol: String, CaseIterable, Sendable
{
    case artNet = "Art-Net"
    case sACN = "sACN"

    public var port: UInt16 { self == .artNet ? 6454 : 5568 }

    /// Highest universe number on the wire.
    public var lastUniverse: Int { self == .artNet ? 32767 : 63999 }
}

/// Where a node's first universe is, as the user sets it.
public struct DMXAddress: Equatable, Sendable
{
    public var dmxProtocol: DMXProtocol
    public var net: Int
    public var subNet: Int
    public var universe: Int

    /// The wire universe: Art-Net's 15-bit Port-Address, or sACN's 1–63999.
    public var firstUniverse: Int
    {
        switch self.dmxProtocol
        {
        case .artNet: return DMXPackets.artNetPortAddress(net: self.net, subNet: self.subNet, universe: self.universe)
        case .sACN: return min(max(self.universe, 1), 63999)
        }
    }

    /// "Net:Sub-Net:Universe" for Art-Net, the number for sACN.
    public func label(_ universe: Int) -> String
    {
        self.dmxProtocol == .artNet ? DMXPackets.artNetLabel(portAddress: universe) : "\(universe)"
    }
}

/// How many universes a run of channels needs, and what doesn't fit.
public struct DMXUniversePlan: Equatable, Sendable
{
    public static let maximumUniverses = 64

    public let universeCount: Int
    public let droppedChannels: Int
    /// Why channels were dropped, for the node's warning.
    public let dropReason: String?

    public init(firstUniverse: Int, startOffset: Int, channelCount: Int, lastUniverse: Int)
    {
        let wanted = max(1, (startOffset + channelCount + 511) / 512)
        let onTheWire = max(0, lastUniverse - firstUniverse + 1)
        self.universeCount = min(wanted, Self.maximumUniverses, onTheWire)
        let fits = max(0, self.universeCount * 512 - startOffset)
        self.droppedChannels = max(0, channelCount - fits)
        if self.droppedChannels == 0 { self.dropReason = nil }
        else if wanted > onTheWire && onTheWire < Self.maximumUniverses { self.dropReason = "past the last universe" }
        else { self.dropReason = "past \(Self.maximumUniverses) universes" }
    }
}

public enum DMXPackets
{
    public static let channelsPerUniverse = 512
    static let artNetIdentifier: [UInt8] = Array("Art-Net".utf8) + [0]
    static let acnPacketIdentifier: [UInt8] = [0x41, 0x53, 0x43, 0x2D, 0x45, 0x31, 0x2E, 0x31, 0x37, 0x00, 0x00, 0x00]

    /// E1.31 framing options.
    public static let sACNPreviewOption: UInt8 = 0x80
    public static let sACNStreamTerminatedOption: UInt8 = 0x40

    /// Art-Net's 15-bit Port-Address from Net:Sub-Net:Universe. Universes past
    /// 15 carry into the Sub-Net, as spill-over universes do.
    public static func artNetPortAddress(net: Int, subNet: Int, universe: Int) -> Int
    {
        min((min(max(net, 0), 127) << 8) + (min(max(subNet, 0), 15) << 4) + max(universe, 0), 32767)
    }

    public static func artNetLabel(portAddress: Int) -> String
    {
        "\(portAddress >> 8):\((portAddress >> 4) & 0xF):\(portAddress & 0xF)"
    }

    public static func sACNMulticastAddress(universe: Int) -> String
    {
        "239.255.\((universe >> 8) & 0xFF).\(universe & 0xFF)"
    }

    /// The same group as an address, without building a string per packet.
    public static func sACNMulticastGroup(universe: Int) -> in_addr
    {
        in_addr(s_addr: (UInt32(239) << 24 | UInt32(255) << 16 | UInt32((universe >> 8) & 0xFF) << 8 | UInt32(universe & 0xFF)).bigEndian)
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

    public enum ArtNetMessage: Equatable
    {
        case dmx(portAddress: Int, channels: ArraySlice<UInt8>)
        case poll
    }

    /// An ArtDmx or ArtPoll, or nil for anything else.
    public static func parseArtNet(_ packet: ArraySlice<UInt8>) -> ArtNetMessage?
    {
        let base = packet.startIndex
        guard packet.count >= 10, packet[base..<(base + 8)].elementsEqual(Self.artNetIdentifier) else { return nil }
        let opCode = Int(packet[base + 8]) | (Int(packet[base + 9]) << 8)
        switch opCode
        {
        case 0x5000:
            guard packet.count >= 18 else { return nil }
            let portAddress = Int(packet[base + 14]) | (Int(packet[base + 15] & 0x7F) << 8)
            let length = min((Int(packet[base + 16]) << 8) | Int(packet[base + 17]), packet.count - 18, 512)
            guard length > 0 else { return nil }
            return .dmx(portAddress: portAddress, channels: packet[(base + 18)..<(base + 18 + length)])
        case 0x2000:
            return .poll
        default:
            return nil
        }
    }

    /// One ArtPollReply (Art-Net 4, 239 bytes) for one advertised port.
    /// `bindIndex` numbers the replies when several nodes answer from one IP.
    public static func artPollReply(ownAddress: in_addr, portAddress: Int, shortName: String,
                                    isReceiving: Bool, bindIndex: Int, replyCount: Int) -> [UInt8]
    {
        var reply = [UInt8](repeating: 0, count: 239)
        reply.replaceSubrange(0..<8, with: Self.artNetIdentifier)
        reply[8] = 0x00; reply[9] = 0x21                                    // OpPollReply
        withUnsafeBytes(of: ownAddress.s_addr) { reply.replaceSubrange(10..<14, with: $0) }   // network order
        reply[14] = 0x36; reply[15] = 0x19                                  // port 6454, little-endian
        reply[18] = UInt8((portAddress >> 8) & 0x7F)                        // NetSwitch
        reply[19] = UInt8((portAddress >> 4) & 0x0F)                        // SubSwitch
        reply[20] = 0x00; reply[21] = 0xFF                                  // OEM: unknown
        let shortBytes = Array(shortName.utf8.prefix(17))
        reply.replaceSubrange(26..<(26 + shortBytes.count), with: shortBytes)
        let longBytes = Array("\(shortName) (Fabric DMX Input)".utf8.prefix(63))
        reply.replaceSubrange(44..<(44 + longBytes.count), with: longBytes)
        let report = Array("#0001 [\(replyCount % 10000)] Fabric receiving".utf8.prefix(63))
        reply.replaceSubrange(108..<(108 + report.count), with: report)
        reply[173] = 1                                                      // one port
        reply[174] = 0x80                                                   // it outputs DMX512 (from Art-Net)
        reply[182] = isReceiving ? 0x80 : 0x00                              // GoodOutput: data flowing
        reply[190] = UInt8(portAddress & 0x0F)                              // SwOut: universe
        withUnsafeBytes(of: ownAddress.s_addr) { reply.replaceSubrange(207..<211, with: $0) }  // BindIp
        reply[211] = UInt8(min(max(bindIndex, 1), 255))                     // BindIndex
        reply[212] = 0x08                                                   // Status2: 15-bit Port-Address
        return reply
    }

    // MARK: - sACN / E1.31

    /// Identifies this sender to receivers; one per launch.
    static let componentIdentifier: [UInt8] = withUnsafeBytes(of: UUID().uuid) { Array($0) }

    /// A full 512-slot E1.31 data packet for `universe` (1–63999).
    public static func writeSACNData(into packet: inout [UInt8], universe: Int, sequence: UInt8, priority: Int,
                                     sourceName: String, options: UInt8 = 0, channels: ArraySlice<UInt8>)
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
        packet.append(contentsOf: [sequence, options])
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

    public struct SACNData: Equatable
    {
        public var universe: Int
        public var sourceIdentifier: [UInt8]   // the sender's CID
        public var priority: Int
        public var sequence: UInt8
        public var options: UInt8
        public var channels: ArraySlice<UInt8>

        public var isPreview: Bool { self.options & DMXPackets.sACNPreviewOption != 0 }
        public var isStreamTerminated: Bool { self.options & DMXPackets.sACNStreamTerminatedOption != 0 }
    }

    /// An E1.31 data packet with DMX (start code 0), or nil.
    public static func parseSACN(_ packet: ArraySlice<UInt8>) -> SACNData?
    {
        let base = packet.startIndex
        guard packet.count >= 126,
              packet[(base + 4)..<(base + 16)].elementsEqual(Self.acnPacketIdentifier),
              packet[(base + 18)..<(base + 22)].elementsEqual([0x00, 0x00, 0x00, 0x04]),    // data packet
              packet[(base + 40)..<(base + 44)].elementsEqual([0x00, 0x00, 0x00, 0x02]),    // DMX framing
              packet[base + 125] == 0x00                                                    // start code: dimmer data
        else { return nil }

        let slotCount = max(((Int(packet[base + 123]) << 8) | Int(packet[base + 124])) - 1, 0)
        let length = min(slotCount, packet.count - 126, 512)
        return SACNData(universe: (Int(packet[base + 113]) << 8) | Int(packet[base + 114]),
                        sourceIdentifier: Array(packet[(base + 22)..<(base + 38)]),
                        priority: Int(packet[base + 108]),
                        sequence: packet[base + 111],
                        options: packet[base + 112],
                        channels: packet[(base + 126)..<(base + 126 + length)])
    }
}

/// sACN's rules for one universe with several sources (E1.31 6.7, 6.9):
/// preview packets are ignored, a source that terminates or goes quiet for
/// 2.5 s is dropped, out-of-order packets are discarded, and the highest
/// priority wins. Sources at the same priority: the latest packet wins.
public struct SACNSourceSelection: Sendable
{
    public static let sourceTimeout: TimeInterval = 2.5

    struct Source: Sendable
    {
        var priority: Int
        var sequence: UInt8
        var lastSeen: TimeInterval
        var channels: [UInt8]
        var address: String
    }

    private(set) var sources: [[UInt8]: Source] = [:]
    private var lastWinner: [UInt8]? = nil

    public init() {}

    /// Takes one packet; true when the universe's output may have changed.
    @discardableResult
    public mutating func receive(_ data: DMXPackets.SACNData, from address: String, at time: TimeInterval) -> Bool
    {
        guard !data.isPreview else { return false }

        if data.isStreamTerminated
        {
            return self.sources.removeValue(forKey: data.sourceIdentifier) != nil
        }

        if let previous = self.sources[data.sourceIdentifier]
        {
            // Discard a packet 1–20 behind the last one: it arrived out of order.
            let difference = Int(Int8(bitPattern: data.sequence &- previous.sequence))
            if difference <= 0 && difference > -20 { return false }
        }

        var channels = self.sources[data.sourceIdentifier]?.channels ?? []
        channels.removeAll(keepingCapacity: true)
        channels.append(contentsOf: data.channels.prefix(512))
        channels.append(contentsOf: repeatElement(0, count: 512 - channels.count))
        self.sources[data.sourceIdentifier] = Source(priority: data.priority, sequence: data.sequence,
                                                     lastSeen: time, channels: channels, address: address)
        return true
    }

    public mutating func expire(at time: TimeInterval)
    {
        self.sources = self.sources.filter { time - $0.value.lastSeen <= Self.sourceTimeout }
    }

    /// The source whose channels the universe shows.
    var winner: Source?
    {
        self.sources.values.max { ($0.priority, $0.lastSeen) < ($1.priority, $1.lastSeen) }
    }
}
