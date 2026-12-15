//
//  DMXSender.swift
//  Fabric
//
//  One UDP socket shared by every DMX Output node. Sends happen on its own
//  serial queue, so rendering never waits on the network. BSD sockets,
//  because Art-Net relies on broadcast, which Network.framework connections
//  don't offer.
//

import Foundation
import Darwin

final class DMXSender: @unchecked Sendable
{
    static let shared = DMXSender()

    private let queue = DispatchQueue(label: "graphics.fabric.dmx.send")
    private let lock = NSLock()
    private var socketDescriptor: Int32 = -1     // used on `queue` only
    private var lastErrorMessage: String? = nil  // guarded by `lock`

    /// The most recent send error, or nil when the last send worked.
    var lastError: String? { self.lock.withLock { self.lastErrorMessage } }

    private init() {}

    /// A dotted IPv4 address, or nil.
    static func address(_ text: String) -> in_addr?
    {
        var address = in_addr()
        return inet_pton(AF_INET, text.trimmingCharacters(in: .whitespaces), &address) == 1 ? address : nil
    }

    /// Sends a copy of `packet`; the caller may reuse its buffer at once.
    func send(_ packet: [UInt8], to address: in_addr, port: UInt16)
    {
        self.queue.async { [self] in
            guard let descriptor = self.openSocketIfNeeded() else { return }

            var destination = sockaddr_in()
            destination.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            destination.sin_family = sa_family_t(AF_INET)
            destination.sin_port = port.bigEndian
            destination.sin_addr = address

            let sentByteCount = packet.withUnsafeBytes { bytes in
                withUnsafePointer(to: &destination) { pointer in
                    pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        sendto(descriptor, bytes.baseAddress, bytes.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
            }
            let message = sentByteCount < 0 ? String(cString: strerror(errno)) : nil
            self.lock.withLock { self.lastErrorMessage = message }
        }
    }

    /// Runs on `queue`.
    private func openSocketIfNeeded() -> Int32?
    {
        if self.socketDescriptor >= 0 { return self.socketDescriptor }

        let descriptor = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard descriptor >= 0 else
        {
            let message = String(cString: strerror(errno))
            self.lock.withLock { self.lastErrorMessage = "socket: \(message)" }
            return nil
        }

        var enabled: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_BROADCAST, &enabled, socklen_t(MemoryLayout<Int32>.size))
        var multicastHops: UInt8 = 8
        setsockopt(descriptor, IPPROTO_IP, IP_MULTICAST_TTL, &multicastHops, socklen_t(MemoryLayout<UInt8>.size))

        self.socketDescriptor = descriptor
        return descriptor
    }
}
