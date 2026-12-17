//
//  DMXSender.swift
//  Fabric
//
//  One UDP socket per DMX Output node, so one node's network error never
//  shows on another. Opened in start, closed in stop, sends on its own serial
//  queue so rendering never waits on the network. BSD sockets, because
//  Art-Net relies on broadcast, which Network.framework connections don't
//  offer.
//

import Foundation
import Darwin
import Synchronization

/// An IPv4 network interface DMX can go out of.
public struct DMXNetworkInterface: Equatable, Sendable
{
    public var name: String            // en0
    public var address: in_addr
    public var broadcast: in_addr?     // directed broadcast, e.g. 192.168.1.255
    public var index: UInt32

    /// "en0 · 192.168.1.20", as the dropdown shows it.
    public var label: String { "\(self.name) · \(DMXNetworkInterface.text(self.address))" }

    public static let automaticLabel = "Automatic"

    public static func == (lhs: Self, rhs: Self) -> Bool
    {
        lhs.name == rhs.name && lhs.address.s_addr == rhs.address.s_addr
    }

    /// Interfaces that are up, IPv4, not loopback; Ethernet / Wi-Fi first.
    public static func available() -> [DMXNetworkInterface]
    {
        var list: UnsafeMutablePointer<ifaddrs>? = nil
        guard getifaddrs(&list) == 0, let first = list else { return [] }
        defer { freeifaddrs(list) }

        var interfaces: [DMXNetworkInterface] = []
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next })
        {
            let entry = pointer.pointee
            let flags = Int32(entry.ifa_flags)
            guard let address = entry.ifa_addr, address.pointee.sa_family == UInt8(AF_INET),
                  flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0 else { continue }

            let name = String(cString: entry.ifa_name)
            let own = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            var broadcast: in_addr? = nil
            if flags & IFF_BROADCAST != 0, let destination = entry.ifa_dstaddr
            {
                broadcast = destination.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            }
            interfaces.append(DMXNetworkInterface(name: name, address: own, broadcast: broadcast, index: if_nametoindex(entry.ifa_name)))
        }
        return interfaces.sorted { ($0.name.hasPrefix("en") ? 0 : 1, $0.name) < ($1.name.hasPrefix("en") ? 0 : 1, $1.name) }
    }

    /// The chosen interface, or for Automatic the first one that can broadcast.
    public static func resolve(_ label: String) -> DMXNetworkInterface?
    {
        let interfaces = Self.available()
        if label != Self.automaticLabel, let chosen = interfaces.first(where: { $0.label == label }) { return chosen }
        return interfaces.first { $0.broadcast != nil } ?? interfaces.first
    }

    /// A dotted IPv4 address, or nil.
    public static func address(_ text: String) -> in_addr?
    {
        var address = in_addr()
        return inet_pton(AF_INET, text.trimmingCharacters(in: .whitespaces), &address) == 1 ? address : nil
    }

    public static func text(_ address: in_addr) -> String
    {
        var characters = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
        var copy = address
        inet_ntop(AF_INET, &copy, &characters, socklen_t(characters.count))
        return String(decoding: characters.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}

final class DMXSender: @unchecked Sendable
{
    private let queue = DispatchQueue(label: "graphics.fabric.dmx.send")
    private let lastErrorMessage = Mutex<String?>(nil)
    private var socketDescriptor: Int32 = -1   // used on `queue` only

    /// This node's most recent send error, or nil when its last send worked.
    var lastError: String? { self.lastErrorMessage.withLock { $0 } }

    /// Opens (or reopens) the socket. With `boundInterface`, every packet
    /// leaves through that interface; multicast always uses `multicastInterface`.
    func open(boundInterface: DMXNetworkInterface?, multicastInterface: DMXNetworkInterface?)
    {
        self.queue.async { [self] in
            self.closeSocket()

            let descriptor = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
            guard descriptor >= 0 else
            {
                let message = String(cString: strerror(errno))
                self.lastErrorMessage.withLock { $0 = "socket: \(message)" }
                return
            }

            var enabled: Int32 = 1
            setsockopt(descriptor, SOL_SOCKET, SO_BROADCAST, &enabled, socklen_t(MemoryLayout<Int32>.size))
            var multicastHops: UInt8 = 8
            setsockopt(descriptor, IPPROTO_IP, IP_MULTICAST_TTL, &multicastHops, socklen_t(MemoryLayout<UInt8>.size))
            if var index = boundInterface?.index, index != 0
            {
                setsockopt(descriptor, IPPROTO_IP, IP_BOUND_IF, &index, socklen_t(MemoryLayout<UInt32>.size))
            }
            if var address = multicastInterface?.address
            {
                setsockopt(descriptor, IPPROTO_IP, IP_MULTICAST_IF, &address, socklen_t(MemoryLayout<in_addr>.size))
            }

            self.socketDescriptor = descriptor
            self.lastErrorMessage.withLock { $0 = nil }
        }
    }

    /// Closes the socket after everything already queued has gone out.
    func close()
    {
        self.queue.async { [self] in self.closeSocket() }
    }

    /// Sends `packet` (the array is copied into the queued work, so the
    /// caller may reuse its buffer at once).
    func send(_ packet: [UInt8], to address: in_addr, port: UInt16)
    {
        self.queue.async { [self] in
            guard self.socketDescriptor >= 0 else { return }

            var destination = sockaddr_in()
            destination.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            destination.sin_family = sa_family_t(AF_INET)
            destination.sin_port = port.bigEndian
            destination.sin_addr = address

            let sentByteCount = packet.withUnsafeBytes { bytes in
                withUnsafePointer(to: &destination) { pointer in
                    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        sendto(self.socketDescriptor, bytes.baseAddress, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
            let message = sentByteCount < 0 ? String(cString: strerror(errno)) : nil
            self.lastErrorMessage.withLock { $0 = message }
        }
    }

    /// Runs on `queue`.
    private func closeSocket()
    {
        if self.socketDescriptor >= 0 { Darwin.close(self.socketDescriptor) }
        self.socketDescriptor = -1
    }
}
