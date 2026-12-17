//
//  DMXReceiver.swift
//  Fabric
//
//  Receives network DMX for DMX Input. One socket per protocol, shared by the
//  DMX Inputs that subscribe to it:
//    Art-Net  UDP 6454: ArtDmx, and ArtPoll answered with one ArtPollReply
//             per subscribed node that answers polls
//    sACN     UDP 5568: E1.31 data, joining each subscribed universe's
//             multicast group, with priority, preview and sequence rules
//  Only subscribed universes are kept. The socket opens with the first
//  subscription and closes, leaving its groups, with the last. Nodes read
//  a snapshot each frame, so the render thread never waits on the network.
//  SO_REUSEPORT lets other apps bind the same port: broadcast and multicast
//  reach all of them, unicast reaches one.
//

import Foundation
import Darwin
import Synchronization

final class DMXReceiver: @unchecked Sendable
{
    struct UniverseData: Sendable
    {
        var channels: [UInt8]
        var source: String
        var packetCount: Int
    }

    /// One DMX Input's interest in a universe.
    struct Subscription: Equatable, Sendable
    {
        var universe: Int
        /// Art-Net: answer polls with this name, or nil to stay hidden.
        var pollName: String?
        var isReceiving: Bool
    }

    static let artNet = DMXReceiver(dmxProtocol: .artNet)
    static let sACN = DMXReceiver(dmxProtocol: .sACN)
    static func shared(for dmxProtocol: DMXProtocol) -> DMXReceiver { dmxProtocol == .artNet ? .artNet : .sACN }

    private struct State
    {
        var subscriptions: [UUID: Subscription] = [:]
        var universes: [Int: UniverseData] = [:]
        var sACNSources: [Int: SACNSourceSelection] = [:]
        var errorMessage: String? = nil
        var pollReplyCount = 0

        var subscribedUniverses: Set<Int> { Set(self.subscriptions.values.map(\.universe)) }

        /// Per packet, so no Set is built.
        func isSubscribed(_ universe: Int) -> Bool { self.subscriptions.values.contains { $0.universe == universe } }
    }

    let dmxProtocol: DMXProtocol
    private let queue: DispatchQueue
    private let state = Mutex(State())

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

    /// Adds or updates a node's subscription; opens the socket if needed.
    func subscribe(_ id: UUID, _ subscription: Subscription)
    {
        let changedUniverse = self.state.withLock { state -> Bool in
            let previous = state.subscriptions[id]
            state.subscriptions[id] = subscription
            return previous?.universe != subscription.universe
        }
        guard changedUniverse else { return }
        self.queue.async { [self] in self.reconcileSocket() }
    }

    /// Removes a node's subscription; closes the socket after the last one.
    func unsubscribe(_ id: UUID)
    {
        let removed = self.state.withLock { $0.subscriptions.removeValue(forKey: id) != nil }
        guard removed else { return }
        self.queue.async { [self] in self.reconcileSocket() }
    }

    func data(universe: Int) -> UniverseData?
    {
        self.state.withLock { $0.universes[universe] }
    }

    var lastError: String? { self.state.withLock { $0.errorMessage } }

    // MARK: - Socket (queue)

    /// Opens or closes the socket, joins or leaves groups, and forgets data
    /// nobody reads, to match the subscriptions.
    private func reconcileSocket()
    {
        let wanted = self.state.withLock { state -> Set<Int> in
            let wanted = state.subscribedUniverses
            state.universes = state.universes.filter { wanted.contains($0.key) }
            state.sACNSources = state.sACNSources.filter { wanted.contains($0.key) }
            return wanted
        }

        guard !wanted.isEmpty else
        {
            self.closeSocket()
            return
        }
        guard self.openSocketIfNeeded() else { return }

        if self.dmxProtocol == .sACN
        {
            for universe in self.joinedGroups.subtracting(wanted) { self.changeMembership(universe: universe, join: false) }
            for universe in wanted.subtracting(self.joinedGroups) { self.changeMembership(universe: universe, join: true) }
        }
    }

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
            Darwin.close(descriptor)
            return self.fail("Can't listen on UDP \(self.dmxProtocol.port): \(message)")
        }

        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: self.queue)
        source.setEventHandler { [weak self] in self?.drain() }
        source.setCancelHandler { Darwin.close(descriptor) }
        source.resume()

        self.socketDescriptor = descriptor
        self.readSource = source
        self.state.withLock { $0.errorMessage = nil }
        return true
    }

    private func closeSocket()
    {
        guard self.socketDescriptor >= 0 else { return }
        for universe in self.joinedGroups { self.changeMembership(universe: universe, join: false) }
        self.readSource?.cancel()   // its cancel handler closes the descriptor
        self.readSource = nil
        self.socketDescriptor = -1
        self.state.withLock { $0.errorMessage = nil }
    }

    private func fail(_ message: String) -> Bool
    {
        self.state.withLock { $0.errorMessage = message }
        return false
    }

    private func changeMembership(universe: Int, join: Bool)
    {
        let group = DMXPackets.sACNMulticastGroup(universe: universe)
        var request = ip_mreq(imr_multiaddr: group, imr_interface: in_addr(s_addr: INADDR_ANY))
        let option = join ? IP_ADD_MEMBERSHIP : IP_DROP_MEMBERSHIP
        if setsockopt(self.socketDescriptor, IPPROTO_IP, option, &request, socklen_t(MemoryLayout<ip_mreq>.size)) == 0 || !join
        {
            if join { self.joinedGroups.insert(universe) } else { self.joinedGroups.remove(universe) }
        }
    }

    /// Reads every waiting datagram.
    private func drain()
    {
        while self.socketDescriptor >= 0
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

    // MARK: - Art-Net (queue)

    private func handleArtNet(_ packet: ArraySlice<UInt8>, from sender: sockaddr_in)
    {
        switch DMXPackets.parseArtNet(packet)
        {
        case .dmx(let portAddress, let channels):
            self.state.withLock { state in
                guard state.isSubscribed(portAddress) else { return }
                var universe = state.universes[portAddress] ?? UniverseData(channels: [], source: "", packetCount: 0)
                universe.channels.removeAll(keepingCapacity: true)
                universe.channels.append(contentsOf: channels)
                universe.channels.append(contentsOf: repeatElement(0, count: 512 - universe.channels.count))
                universe.source = DMXNetworkInterface.text(sender.sin_addr)
                universe.packetCount += 1
                state.universes[portAddress] = universe
            }
        case .poll:
            self.replyToPoll(from: sender)
        case nil:
            break
        }
    }

    /// One reply per subscribed node that answers polls.
    private func replyToPoll(from poller: sockaddr_in)
    {
        let (advertised, replyCount) = self.state.withLock { state -> ([Subscription], Int) in
            state.pollReplyCount += 1
            let advertised = state.subscriptions.values
                .filter { $0.pollName != nil }
                .sorted { ($0.universe, $0.pollName ?? "") < ($1.universe, $1.pollName ?? "") }
            return (advertised, state.pollReplyCount)
        }
        guard !advertised.isEmpty, let ownAddress = Self.localIPv4Address(facing: poller.sin_addr) else { return }

        var destination = poller
        destination.sin_port = DMXProtocol.artNet.port.bigEndian
        for (index, subscription) in advertised.enumerated()
        {
            let reply = DMXPackets.artPollReply(ownAddress: ownAddress, portAddress: subscription.universe,
                                                shortName: subscription.pollName ?? "Fabric",
                                                isReceiving: subscription.isReceiving,
                                                bindIndex: index + 1, replyCount: replyCount)
            _ = reply.withUnsafeBytes { bytes in
                withUnsafePointer(to: &destination) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        sendto(self.socketDescriptor, bytes.baseAddress, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
        }
    }

    /// This Mac's IPv4 address on the same subnet as `peer`, else the first
    /// one (a poll from this Mac, on 127.0.0.1, still gets a real address).
    static func localIPv4Address(facing peer: in_addr) -> in_addr?
    {
        var list: UnsafeMutablePointer<ifaddrs>? = nil
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(list) }

        var fallback: in_addr? = nil
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next })
        {
            let entry = pointer.pointee
            guard let address = entry.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  let netmask = entry.ifa_netmask else { continue }
            let flags = Int32(entry.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 else { continue }

            let own = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            let mask = netmask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            if own.s_addr & mask.s_addr == peer.s_addr & mask.s_addr { return own }
            if fallback == nil { fallback = own }
        }
        return fallback
    }

    // MARK: - sACN (queue)

    private func handleSACN(_ packet: ArraySlice<UInt8>, from sender: sockaddr_in)
    {
        guard let data = DMXPackets.parseSACN(packet) else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let address = DMXNetworkInterface.text(sender.sin_addr)

        self.state.withLock { state in
            guard state.isSubscribed(data.universe) else { return }
            var selection = state.sACNSources[data.universe] ?? SACNSourceSelection()
            selection.expire(at: now)
            let changed = selection.receive(data, from: address, at: now)
            state.sACNSources[data.universe] = selection
            guard changed, let winner = selection.winner else { return }

            var universe = state.universes[data.universe] ?? UniverseData(channels: [], source: "", packetCount: 0)
            universe.channels = winner.channels
            universe.source = winner.address
            universe.packetCount += 1
            state.universes[data.universe] = universe
        }
    }
}
