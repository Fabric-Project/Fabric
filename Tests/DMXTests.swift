//
//  DMXTests.swift
//  FabricTests
//
//  Packet bytes, addressing and channel layouts for the DMX nodes. None of
//  these touch the network or the GPU.
//

import XCTest
import simd
@testable import Fabric

final class DMXTests: XCTestCase
{
    // MARK: - Art-Net

    func testArtNetPortAddressSplitsNetSubNetUniverse()
    {
        XCTAssertEqual(DMXPackets.artNetPortAddress(net: 0, subNet: 0, universe: 0), 0)
        XCTAssertEqual(DMXPackets.artNetPortAddress(net: 1, subNet: 2, universe: 3), 0x123)
        XCTAssertEqual(DMXPackets.artNetPortAddress(net: 0, subNet: 0, universe: 16), 16, "spill-over carries into the Sub-Net")
        XCTAssertEqual(DMXPackets.artNetPortAddress(net: 200, subNet: 99, universe: 0), 0x7FF0, "Net and Sub-Net clamp")
        XCTAssertEqual(DMXPackets.artNetLabel(portAddress: 0x123), "1:2:3")
    }

    func testArtDmxHeaderAndPadding()
    {
        var packet: [UInt8] = []
        DMXPackets.writeArtDmx(into: &packet, portAddress: 0x123, sequence: 7, channels: [10, 20, 30][...])

        XCTAssertEqual(Array(packet[0..<8]), Array("Art-Net".utf8) + [0])
        XCTAssertEqual(packet[8], 0x00); XCTAssertEqual(packet[9], 0x50)       // OpDmx
        XCTAssertEqual(packet[11], 14)                                           // protocol version
        XCTAssertEqual(packet[12], 7)                                            // sequence
        XCTAssertEqual(packet[14], 0x23); XCTAssertEqual(packet[15], 0x01)      // SubUni, Net
        XCTAssertEqual(packet[16], 0); XCTAssertEqual(packet[17], 4)            // odd length rounds up to even
        XCTAssertEqual(Array(packet[18...]), [10, 20, 30, 0])
    }

    func testArtDmxReusesBufferCapacity()
    {
        var packet: [UInt8] = []
        let channels = [UInt8](repeating: 255, count: 512)
        DMXPackets.writeArtDmx(into: &packet, portAddress: 0, sequence: 1, channels: channels[...])
        let capacity = packet.capacity
        DMXPackets.writeArtDmx(into: &packet, portAddress: 0, sequence: 2, channels: channels[...])
        XCTAssertEqual(packet.count, 18 + 512)
        XCTAssertEqual(packet.capacity, capacity)
    }

    // MARK: - sACN

    func testSACNPacketLayout()
    {
        var packet: [UInt8] = []
        DMXPackets.writeSACNData(into: &packet, universe: 0x0102, sequence: 9, priority: 150,
                                 sourceName: "Fabric", channels: [1, 2, 3][...])

        XCTAssertEqual(packet.count, 126 + 512)
        XCTAssertEqual(Array(packet[4..<16]), DMXPackets.acnPacketIdentifier)
        XCTAssertEqual(Array(packet[18..<22]), [0, 0, 0, 4])                     // root vector
        XCTAssertEqual(Array(packet[40..<44]), [0, 0, 0, 2])                     // framing vector
        XCTAssertEqual(Array(packet[44..<50]), Array("Fabric".utf8))
        XCTAssertEqual(packet[108], 150)                                         // priority
        XCTAssertEqual(packet[111], 9)                                           // sequence
        XCTAssertEqual(packet[113], 0x01); XCTAssertEqual(packet[114], 0x02)    // universe
        XCTAssertEqual(packet[117], 0x02)                                        // DMP set property
        XCTAssertEqual((Int(packet[123]) << 8) | Int(packet[124]), 513)          // property value count
        XCTAssertEqual(packet[125], 0)                                           // start code
        XCTAssertEqual(Array(packet[126..<130]), [1, 2, 3, 0])

        // Flags + length of each layer covers the rest of the packet.
        func layerLength(at offset: Int) -> Int { (Int(packet[offset] & 0x0F) << 8) | Int(packet[offset + 1]) }
        XCTAssertEqual(layerLength(at: 16), packet.count - 16)
        XCTAssertEqual(layerLength(at: 38), packet.count - 38)
        XCTAssertEqual(layerLength(at: 115), packet.count - 115)
    }

    func testSACNMulticastAddress()
    {
        XCTAssertEqual(DMXPackets.sACNMulticastAddress(universe: 1), "239.255.0.1")
        XCTAssertEqual(DMXPackets.sACNMulticastAddress(universe: 0x0203), "239.255.2.3")
    }

    // MARK: - Fixture layout

    func testFixtureLayoutSixteenBitFixedAndSkip()
    {
        let layout = DMXFixtureLayout(text: "pan16, dimmer; fixed:255, skip, red", knownControlNames: DMXFixtureNode.controlNames)
        XCTAssertTrue(layout.unknownEntries.isEmpty)
        XCTAssertEqual(layout.channelCount, 6)
        XCTAssertEqual(layout.channelMap, "1-2 pan, 3 dimmer, 4 =255, 5 –, 6 red")

        var channels = ContiguousArray<Float>()
        layout.write(into: &channels) { name in
            switch name
            {
            case "pan": return 0.5
            case "dimmer": return 1
            case "red": return 0.25
            default: return 0
            }
        }
        let bytes = channels.map { Int(($0 * 255).rounded()) }
        // 0.5 × 65535 = 32768 (rounded) = 0x80 coarse, 0x00 fine.
        XCTAssertEqual(bytes, [0x80, 0x00, 255, 255, 0, 64])
    }

    func testFixtureLayoutReportsUnknownEntries()
    {
        let layout = DMXFixtureLayout(text: "dimmer, sparkle, fixed:abc", knownControlNames: DMXFixtureNode.controlNames)
        XCTAssertEqual(layout.unknownEntries, ["sparkle", "fixed:abc"])
        XCTAssertEqual(layout.channelCount, 1)
    }

    // MARK: - Pixel Map layout

    func testPixelMapLineEndpoints()
    {
        let layout = PixelMapLayout(shape: .line, pixelCount: 3, start: simd_float2(0, 0.5), end: simd_float2(1, 0.5),
                                    columns: 1, rows: 1, wiring: .rows)
        XCTAssertEqual(layout.points(), [simd_float2(0, 0.5), simd_float2(0.5, 0.5), simd_float2(1, 0.5)])
    }

    func testPixelMapGridSnakeOrder()
    {
        let layout = PixelMapLayout(shape: .grid, pixelCount: 0, start: .zero, end: .one,
                                    columns: 3, rows: 2, wiring: .rowsSnake)
        let columnsInOrder = layout.points().map { Int($0.x * 3) }
        let rowsInOrder = layout.points().map { Int($0.y * 2) }
        XCTAssertEqual(columnsInOrder, [0, 1, 2, 2, 1, 0])
        XCTAssertEqual(rowsInOrder, [0, 0, 0, 1, 1, 1])

        let columnSnake = PixelMapLayout(shape: .grid, pixelCount: 0, start: .zero, end: .one,
                                         columns: 2, rows: 2, wiring: .columnsSnake)
        XCTAssertEqual(columnSnake.points().map { Int($0.y * 2) }, [0, 1, 1, 0])
    }

    func testColorOrdersAndWhiteExtraction()
    {
        var channels = ContiguousArray<Float>()
        PixelColorOrder.grb.append(simd_float3(0.1, 0.2, 0.3), to: &channels)
        XCTAssertEqual(Array(channels), [0.2, 0.1, 0.3])

        channels.removeAll()
        PixelColorOrder.rgbw.append(simd_float3(1, 0.5, 0.5), to: &channels)
        XCTAssertEqual(Array(channels), [0.5, 0, 0, 0.5])

        XCTAssertEqual(PixelColorOrder.allCases.map(\.channelsPerPixel), [3, 3, 3, 3, 3, 3, 4, 4, 1])
    }
}
