//
//  DMXTests.swift
//  FabricTests
//
//  Wire formats, addressing and sACN source rules for DMX Output and DMX
//  Input. None of these touch the network.
//

import Testing
import Foundation
@testable import Fabric

@Suite("DMX")
struct DMXTests
{
    // MARK: - Addressing

    @Test("Art-Net Port-Address from Net:Sub-Net:Universe")
    func artNetPortAddress()
    {
        #expect(DMXPackets.artNetPortAddress(net: 0, subNet: 0, universe: 0) == 0)
        #expect(DMXPackets.artNetPortAddress(net: 1, subNet: 2, universe: 3) == 0x123)
        #expect(DMXPackets.artNetPortAddress(net: 0, subNet: 0, universe: 16) == 16, "spill-over carries into the Sub-Net")
        #expect(DMXPackets.artNetPortAddress(net: 200, subNet: 99, universe: 0) == 0x7FF0, "Net and Sub-Net clamp")
        #expect(DMXPackets.artNetLabel(portAddress: 0x123) == "1:2:3")
    }

    @Test("sACN universe 0 reads as 1; multicast group")
    func sACNAddress()
    {
        #expect(DMXAddress(dmxProtocol: .sACN, net: 5, subNet: 5, universe: 0).firstUniverse == 1)
        #expect(DMXPackets.sACNMulticastAddress(universe: 0x0203) == "239.255.2.3")
        #expect(DMXNetworkInterface.text(DMXPackets.sACNMulticastGroup(universe: 0x0203)) == "239.255.2.3")
    }

    @Test("Universe plan reports channels it can't send")
    func universePlan()
    {
        let fits = DMXUniversePlan(firstUniverse: 0, startOffset: 0, channelCount: 1024, lastUniverse: 32767)
        #expect(fits.universeCount == 2 && fits.droppedChannels == 0 && fits.dropReason == nil)

        let tooMany = DMXUniversePlan(firstUniverse: 0, startOffset: 0, channelCount: 64 * 512 + 100, lastUniverse: 32767)
        #expect(tooMany.universeCount == 64 && tooMany.droppedChannels == 100)
        #expect(tooMany.dropReason == "past 64 universes")

        let atTheEnd = DMXUniversePlan(firstUniverse: 32767, startOffset: 10, channelCount: 1024, lastUniverse: 32767)
        #expect(atTheEnd.universeCount == 1 && atTheEnd.droppedChannels == 1024 - 502)
        #expect(atTheEnd.dropReason == "past the last universe")
    }

    // MARK: - Art-Net

    @Test("ArtDmx header, padding and round trip")
    func artDmx()
    {
        var packet: [UInt8] = []
        DMXPackets.writeArtDmx(into: &packet, portAddress: 0x123, sequence: 7, channels: [10, 20, 30][...])

        #expect(Array(packet[0..<8]) == Array("Art-Net".utf8) + [0])
        #expect(packet[8] == 0x00 && packet[9] == 0x50)          // OpDmx
        #expect(packet[11] == 14)                                // protocol version
        #expect(packet[12] == 7)                                 // sequence
        #expect(packet[14] == 0x23 && packet[15] == 0x01)        // SubUni, Net
        #expect(packet[16] == 0 && packet[17] == 4)              // odd length rounds up to even
        #expect(Array(packet[18...]) == [10, 20, 30, 0])

        guard case .dmx(let portAddress, let channels) = DMXPackets.parseArtNet(packet[...]) else
        {
            Issue.record("ArtDmx did not parse")
            return
        }
        #expect(portAddress == 0x123)
        #expect(Array(channels) == [10, 20, 30, 0])
    }

    @Test("Art-Net writer keeps its buffer's capacity")
    func artDmxReusesBuffer()
    {
        var packet: [UInt8] = []
        let channels = [UInt8](repeating: 255, count: 512)
        DMXPackets.writeArtDmx(into: &packet, portAddress: 0, sequence: 1, channels: channels[...])
        let capacity = packet.capacity
        DMXPackets.writeArtDmx(into: &packet, portAddress: 0, sequence: 2, channels: channels[...])
        #expect(packet.count == 18 + 512)
        #expect(packet.capacity == capacity)
    }

    @Test("ArtPollReply carries the port and bind index")
    func artPollReply()
    {
        let reply = DMXPackets.artPollReply(ownAddress: in_addr(s_addr: UInt32(0x0A00_00C0).bigEndian),
                                            portAddress: 0x123, shortName: "Stage", isReceiving: true,
                                            bindIndex: 2, replyCount: 1)
        #expect(reply.count == 239)
        #expect(reply[8] == 0x00 && reply[9] == 0x21)            // OpPollReply
        #expect(reply[18] == 0x01 && reply[19] == 0x02)          // NetSwitch, SubSwitch
        #expect(reply[190] == 0x03)                              // SwOut
        #expect(reply[182] == 0x80)                              // GoodOutput: data flowing
        #expect(reply[211] == 2)                                 // BindIndex
        #expect(Array(reply[26..<31]) == Array("Stage".utf8))
        #expect(DMXPackets.parseArtNet([UInt8](reply)[...]) == nil, "a reply is not data or a poll")
    }

    // MARK: - sACN

    @Test("sACN data packet layout and round trip")
    func sACNPacket()
    {
        var packet: [UInt8] = []
        DMXPackets.writeSACNData(into: &packet, universe: 0x0102, sequence: 9, priority: 150,
                                 sourceName: "Fabric", channels: [1, 2, 3][...])

        #expect(packet.count == 126 + 512)
        #expect(Array(packet[44..<50]) == Array("Fabric".utf8))
        #expect(packet[108] == 150)                              // priority
        #expect(packet[111] == 9)                                // sequence
        #expect(packet[113] == 0x01 && packet[114] == 0x02)      // universe
        #expect((Int(packet[123]) << 8) | Int(packet[124]) == 513)
        #expect(packet[125] == 0)                                // start code

        func layerLength(at offset: Int) -> Int { (Int(packet[offset] & 0x0F) << 8) | Int(packet[offset + 1]) }
        #expect(layerLength(at: 16) == packet.count - 16)
        #expect(layerLength(at: 38) == packet.count - 38)
        #expect(layerLength(at: 115) == packet.count - 115)

        let parsed = DMXPackets.parseSACN(packet[...])
        #expect(parsed?.universe == 0x0102)
        #expect(parsed?.priority == 150)
        #expect(parsed?.sequence == 9)
        #expect(parsed.map { Array($0.channels.prefix(4)) } == [1, 2, 3, 0])
        #expect(parsed?.sourceIdentifier == DMXPackets.componentIdentifier)
    }

    @Test("sACN stream-terminated option is written and read")
    func sACNTerminated()
    {
        var packet: [UInt8] = []
        DMXPackets.writeSACNData(into: &packet, universe: 1, sequence: 1, priority: 100, sourceName: "Fabric",
                                 options: DMXPackets.sACNStreamTerminatedOption, channels: [][...])
        #expect(packet[112] == 0x40)
        #expect(DMXPackets.parseSACN(packet[...])?.isStreamTerminated == true)
    }

    // MARK: - sACN source rules

    private func data(source: UInt8, priority: Int, sequence: UInt8, level: UInt8, options: UInt8 = 0) -> DMXPackets.SACNData
    {
        DMXPackets.SACNData(universe: 1, sourceIdentifier: [UInt8](repeating: source, count: 16),
                            priority: priority, sequence: sequence, options: options, channels: [level][...])
    }

    @Test("Highest priority wins; same priority, latest wins")
    func sACNPriority()
    {
        var selection = SACNSourceSelection()
        selection.receive(self.data(source: 1, priority: 100, sequence: 1, level: 10), from: "a", at: 0)
        selection.receive(self.data(source: 2, priority: 150, sequence: 1, level: 20), from: "b", at: 0.1)
        selection.receive(self.data(source: 1, priority: 100, sequence: 2, level: 30), from: "a", at: 0.2)
        #expect(selection.winner?.channels.first == 20)

        selection.receive(self.data(source: 3, priority: 150, sequence: 1, level: 40), from: "c", at: 0.3)
        #expect(selection.winner?.channels.first == 40)
    }

    @Test("Out-of-order packets and preview data are ignored")
    func sACNSequenceAndPreview()
    {
        var selection = SACNSourceSelection()
        let first = selection.receive(self.data(source: 1, priority: 100, sequence: 10, level: 10), from: "a", at: 0)
        let behind = selection.receive(self.data(source: 1, priority: 100, sequence: 9, level: 99), from: "a", at: 0.1)
        let repeated = selection.receive(self.data(source: 1, priority: 100, sequence: 10, level: 99), from: "a", at: 0.1)
        let restarted = selection.receive(self.data(source: 1, priority: 100, sequence: 200, level: 50), from: "a", at: 0.2)
        let preview = selection.receive(self.data(source: 2, priority: 200, sequence: 1, level: 77, options: DMXPackets.sACNPreviewOption),
                                        from: "b", at: 0.3)
        #expect(first)
        #expect(!behind)
        #expect(!repeated)
        #expect(restarted, "a jump of 20 or more is a restarted source")
        #expect(!preview)
        #expect(selection.winner?.channels.first == 50)
    }

    @Test("A terminated or silent source is dropped")
    func sACNSourceLoss()
    {
        var selection = SACNSourceSelection()
        selection.receive(self.data(source: 1, priority: 100, sequence: 1, level: 10), from: "a", at: 0)
        selection.receive(self.data(source: 2, priority: 150, sequence: 1, level: 20), from: "b", at: 0)
        selection.receive(self.data(source: 2, priority: 150, sequence: 2, level: 0, options: DMXPackets.sACNStreamTerminatedOption),
                          from: "b", at: 1)
        #expect(selection.winner?.channels.first == 10)

        selection.expire(at: 3)
        #expect(selection.winner == nil)
    }
}
