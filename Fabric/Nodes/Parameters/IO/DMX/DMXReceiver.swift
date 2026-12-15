//
//  DMXReceiver.swift
//  Fabric
//
//  Receives network DMX for DMX Input. One shared socket per protocol:
//    Art-Net  UDP 6454: ArtDmx data, and ArtPoll, answered with ArtPollReply
//             so desks list Fabric as a node
//    sACN     UDP 5568: E1.31 data, joining each universe's multicast group
//  The newest data of every universe is kept; nodes read it each frame, so
//  the render thread never waits on the network. The socket allows other apps
//  to bind the same port (SO_REUSEPORT): broadcast and multicast reach all of
//  them, unicast reaches one.
//

import Foundation
import Darwin

final class DMXReceiver: @unchecked Sendable
{
    struct UniverseData
    {
        var channels: [UInt8]
        var receivedAt: Date
        var source: String
        var packetCount: Int
    }

    /// What ArtPollReply advertises.
    struct Advertisement: Equatable
    {
        var portAddress: Int
        var shortName: String
        var isReceiving: Bool
    }

    static let artNet = DMXReceiver(dmxProtocol: .artNet)
    static let sACN = DMXReceiver(dmxProtocol: .sACN)
    static func shared(for dmxProtocol: DMXProtocol) -> DMXReceiver { dmxProtocol == .artNet ? .artNet : .sACN }

    let dmxProtocol: DMXProtocol
    private let queue: DispatchQueue
    private let lock = NSLock()

    // Guarded by `lock`.
    private var universes: [Int: UniverseData] = [:]
    private var errorMessage: String? = nil
    private var advertisement: Advertisement? = nil
    private var pollReplyCount = 0

    // Used on `queue` only.
    private var socketDescriptor: Int32 = -1
    private var readSource: DispatchSourceRead? = nil
    private var joinedGroups: Set<Int> = []
    private var buffer = [UInt8](repeating: 0, count: 2048)

    private init(dmxProtocol: DMXProtocol)
    {
        self.dmxProtocol = dmxProtocol
        self.queue = DispatchQueue(label: "graphics.fabric.dmx.receive.\(dmxProtocol.port)")
    }

    // MARK: - Node interface

    /// Opens the socket if needed and, for sACN, joins the universe's group.
    func listen(universe: Int)
    {
        self.queue.async { [self] in
            guard self.openSocketIfNeeded() else { return }
            if self.dmxProtocol == .sACN { self.joinMulticastGroup(universe: universe) }
        }
    }

    func advertise(_ advertisement: Advertisement?)
    {
        self.lock.withLock { self.advertisement = advertisement }
    }

    func data(universe: Int) -> UniverseData?
    {
        self.lock.withLock { self.universes[universe] }
    }

    var lastError: String? { self.lock.withLock { self.errorMessage } }
    var pollReplies: Int { self.lock.withLock { self.pollReplyCount } }

    // MARK: - Socket

    private func openSocketIfNeeded() -> Bool
    {
        if self.socketDescriptor >= 0 { return true }

        let descriptor = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard descriptor >= 0 else { return self.fail("socket: \(String(cString: strerror(errno)))") }

        var enabled: Int32 = 1
        let size = socklen_t(MemoryLayout<Int32>.size)
        setsockopt(descriptor, SOL_SOCKET, SO_REUSEADDR, &enabled, size)
        setsockopt(descriptor, SOL_SOCKET, SO_REUSEPORT, &enabled, size)
        setsockopt(descriptor, SOL_SOCKET, SO_BROADCAST, &enabled, size)
        _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = self.dmxProtocol.port.bigEndian
        address.sin_addr = in_addr(s_addr: INADDR_ANY)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else
        {
            let message = String(cString: strerror(errno))
            close(descriptor)
            return self.fail("Can't listen on UDP \(self.dmxProtocol.port): \(message)")
        }

        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: self.queue)
        source.setEventHandler { [weak self] in self?.drain() }
        source.setCancelHandler { close(descriptor) }
        source.resume()

        self.socketDescriptor = descriptor
        self.readSource = source
        self.lock.withLock { self.errorMessage = nil }
        return true
    }

    private func fail(_ message: String) -> Bool
    {
        self.lock.withLock { self.errorMessage = message }
        return false
    }

    private func joinMulticastGroup(universe: Int)
    {
        guard !self.joinedGroups.contains(universe),
              let group = DMXSender.address(DMXPackets.sACNMulticastAddress(universe: universe)) else { return }
        var request = ip_mreq(imr_multiaddr: group, imr_interface: in_addr(s_addr: INADDR_ANY))
        if setsockopt(self.socketDescriptor, IPPROTO_IP, IP_ADD_MEMBERSHIP, &request, socklen_t(MemoryLayout<ip_mreq>.size)) == 0
        {
            self.joinedGroups.insert(universe)
        }
    }

    /// Reads every waiting datagram.
    private func drain()
    {
        while true
        {
            var sender = sockaddr_in()
            var senderLength = socklen_t(MemoryLayout<sockaddr_in>.size)
            let count = self.buffer.withUnsafeMutableBytes { bytes in
                withUnsafeMutablePointer(to: &sender) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        recvfrom(self.socketDescriptor, bytes.baseAddress, bytes.count, 0, $0, &senderLength)
                    }
                }
            }
            guard count > 0 else { return }   // EAGAIN: nothing more for now

            let packet = self.buffer[0..<count]
            switch self.dmxProtocol
            {
            case .artNet: self.handleArtNet(packet, from: sender)
            case .sACN: self.handleSACN(packet, from: sender)
            }
        }
    }

    private func store(universe: Int, channels: ArraySlice<UInt8>, from sender: sockaddr_in)
    {
        var padded = Array(channels.prefix(DMXPackets.channelsPerUniverse))
        if padded.count < DMXPackets.channelsPerUniverse
        {
            padded += [UInt8](repeating: 0, count: DMXPackets.channelsPerUniverse - padded.count)
        }
        var addressText = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        var senderAddress = sender.sin_addr
        inet_ntop(AF_INET, &senderAddress, &addressText, socklen_t(addressText.count))
        let source = String(decoding: addressText.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        self.lock.withLock {
            let packetCount = (self.universes[universe]?.packetCount ?? 0) + 1
            self.universes[universe] = UniverseData(channels: padded, receivedAt: Date(), source: source, packetCount: packetCount)
        }
    }

    // MARK: - Art-Net

    private func handleArtNet(_ packet: ArraySlice<UInt8>, from sender: sockaddr_in)
    {
        guard packet.count >= 10, packet[0..<8].elementsEqual(DMXPackets.artNetIdentifier) else { return }
        let opCode = Int(packet[8]) | (Int(packet[9]) << 8)

        switch opCode
        {
        case 0x5000:   // ArtDmx
            guard packet.count >= 18 else { return }
            let portAddress = Int(packet[14]) | (Int(packet[15] & 0x7F) << 8)
            let length = min((Int(packet[16]) << 8) | Int(packet[17]), packet.count - 18, 512)
            guard length > 0 else { return }
            self.store(universe: portAddress, channels: packet[18..<(18 + length)], from: sender)

        case 0x2000:   // ArtPoll: say who we are
            self.replyToPoll(from: sender)

        default:
            break
        }
    }

    private func replyToPoll(from poller: sockaddr_in)
    {
        guard let advertisement = self.lock.withLock({ self.advertisement }),
              let ownAddress = Self.localIPv4Address(facing: poller.sin_addr) else { return }

        var reply = [UInt8](repeating: 0, count: 239)
        reply.replaceSubrange(0..<8, with: DMXPackets.artNetIdentifier)
        reply[8] = 0x00; reply[9] = 0x21                                    // OpPollReply
        withUnsafeBytes(of: ownAddress.s_addr) { reply.replaceSubrange(10..<14, with: $0) }   // network order
        reply[14] = 0x36; reply[15] = 0x19                                  // port 6454, little-endian
        reply[18] = UInt8((advertisement.portAddress >> 8) & 0x7F)          // NetSwitch
        reply[19] = UInt8((advertisement.portAddress >> 4) & 0x0F)          // SubSwitch
        reply[20] = 0x00; reply[21] = 0xFF                                  // OEM: unknown
        let shortName = Array(advertisement.shortName.utf8.prefix(17))
        reply.replaceSubrange(26..<(26 + shortName.count), with: shortName)
        let longName = Array("\(advertisement.shortName) (Fabric DMX Input)".utf8.prefix(63))
        reply.replaceSubrange(44..<(44 + longName.count), with: longName)
        let report = Array("#0001 [\(self.pollReplies)] Fabric receiving".utf8.prefix(63))
        reply.replaceSubrange(108..<(108 + report.count), with: report)
        reply[173] = 1                                                      // one port
        reply[174] = 0x80                                                   // it outputs DMX512 (from Art-Net)
        reply[182] = advertisement.isReceiving ? 0x80 : 0x00                // GoodOutput: data flowing
        reply[190] = UInt8(advertisement.portAddress & 0x0F)               // SwOut: universe
        reply[200] = 0x00                                                   // StNode
        withUnsafeBytes(of: ownAddress.s_addr) { reply.replaceSubrange(207..<211, with: $0) }  // BindIp
        reply[211] = 1                                                      // BindIndex
        reply[212] = 0x08                                                   // Status2: 15-bit Port-Address

        var destination = poller
        destination.sin_port = DMXProtocol.artNet.port.bigEndian
        _ = reply.withUnsafeBytes { bytes in
            withUnsafePointer(to: &destination) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    sendto(self.socketDescriptor, bytes.baseAddress, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        self.lock.withLock { self.pollReplyCount += 1 }
    }

    /// This Mac's IPv4 address on the same subnet as `peer`, else on Wi-Fi / Ethernet.
    static func localIPv4Address(facing peer: in_addr) -> in_addr?
    {
        var interfaces: UnsafeMutablePointer<ifaddrs>? = nil
        guard getifaddrs(&interfaces) == 0, let first = interfaces else { return nil }
        defer { freeifaddrs(interfaces) }

        var fallback: in_addr? = nil
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next })
        {
            let interface = pointer.pointee
            guard let address = interface.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  let netmask = interface.ifa_netmask else { continue }
            let flags = Int32(interface.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 else { continue }

            let own = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            let mask = netmask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            if own.s_addr & mask.s_addr == peer.s_addr & mask.s_addr { return own }
            if fallback == nil { fallback = own }
        }
        // A poll from this same Mac (127.0.0.1) still gets a real address.
        return fallback
    }

    // MARK: - sACN

    private func handleSACN(_ packet: ArraySlice<UInt8>, from sender: sockaddr_in)
    {
        guard packet.count >= 126,
              packet[4..<16].elementsEqual(DMXPackets.acnPacketIdentifier),
              packet[18..<22].elementsEqual([0x00, 0x00, 0x00, 0x04]),        // data packet
              packet[40..<44].elementsEqual([0x00, 0x00, 0x00, 0x02]),        // DMX framing
              packet[125] == 0x00                                             // start code: dimmer data
        else { return }
        if packet[112] & 0x40 != 0 { return }                                 // stream terminated
        let universe = (Int(packet[113]) << 8) | Int(packet[114])
        let slotCount = max(((Int(packet[123]) << 8) | Int(packet[124])) - 1, 0)
        let length = min(slotCount, packet.count - 126, 512)
        guard length > 0 else { return }
        self.store(universe: universe, channels: packet[126..<(126 + length)], from: sender)
    }
}
