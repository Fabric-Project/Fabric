//
//  DMXOutputNode.swift
//  Fabric
//
//  Sends channel values (0…1) to lights over Art-Net or sACN. Values past
//  channel 512 continue in the following universes.
//

import Foundation
import Satin
import Metal

public class DMXOutputNode: Node
{
    override public class var name: String { "DMX Output" }
    override public class var nodeType: Node.NodeType { .Parameter(parameterType: .IO) }
    // Consumer: runs every frame, so it keeps sending when nothing changes.
    override public class var nodeExecutionMode: Node.ExecutionMode { .Consumer }
    override public class var nodeTimeMode: Node.TimeMode { .TimeBase }
    override public class var nodeDescription: String {
        "Sends DMX to lights over the network with Art-Net or sACN (E1.31). Channels are 0–1 values, placed from Start Channel of the first universe (Art-Net: Net:Sub-Net:Universe; sACN: Universe); past channel 512 they continue in the next universes, up to 64. Destination: the light or node's IP for unicast; empty sends Art-Net to the Interface's broadcast address and sACN to its multicast group. Sends when values change, up to Max Rate, and repeats once a second so receivers don't time out. When Off: Blackout sends zeros (and sACN's stream-terminated) when Enabled goes off or the patch stops; Hold leaves the lights as they are."
    }

    enum WhenOff: String, CaseIterable { case blackout = "Blackout", hold = "Hold" }

    /// Receivers drop a source that goes quiet; resend at least this often.
    private static let keepAliveInterval: TimeInterval = 1.0

    override public class func registerPorts() -> [(name: String, port: Port)]
    {
        super.registerPorts() +
        [
            ("inputChannels", NodePort<ContiguousArray<Float>>(name: "Channels", kind: .Inlet, description: "Channel values, 0–1 (sent as 0–255), in order from Start Channel")),
            ("inputEnabled", ParameterPort(parameter: BoolParameter("Enabled", true, .toggle, "Send DMX"))),
            ("inputWhenOff", ParameterPort(parameter: StringParameter("When Off", WhenOff.blackout.rawValue, WhenOff.allCases.map(\.rawValue), .dropdown, "What the lights do when Enabled goes off or the patch stops: Blackout sends zeros once (and tells sACN receivers the stream ended); Hold sends nothing more"))),
        ]
        + DMXAddressPorts.ports(universeHelp: "First universe. Art-Net: 0–15 within the Sub-Net (higher values carry into the next Sub-Net). sACN: 1–63999 (0 is sent as 1)")
        +
        [
            ("inputInterface", ParameterPort(parameter: StringParameter("Interface", DMXNetworkInterface.automaticLabel, [DMXNetworkInterface.automaticLabel], .dropdown, "Network the lights are on. Automatic: the first Ethernet or Wi-Fi network. Choosing one sends only through it"))),
            ("inputDestination", ParameterPort(parameter: StringParameter("Destination", "", .inputfield, "IPv4 address of the node or light (unicast, most reliable). Empty: Art-Net goes to the Interface's broadcast address, sACN to its multicast group"))),
            ("inputStartChannel", ParameterPort(parameter: IntParameter("Start Channel", 1, 1, 512, .inputfield, "DMX address of the first value in the first universe"))),
            ("inputMaxRate", ParameterPort(parameter: FloatParameter("Max Rate", 40.0, 1.0, 44.0, .inputfield, "Most packets per second per universe (DMX itself runs at about 44)"))),
            ("inputPriority", ParameterPort(parameter: IntParameter("Priority", 100, 0, 200, .inputfield, "sACN: when several sources send the same universe, the highest priority wins"))),
            ("outputUniverses", NodePort<Int>(name: "Universes", kind: .Outlet, description: "Universes being sent")),
        ]
    }

    public var inputChannels: NodePort<ContiguousArray<Float>>  { port(named: "inputChannels") }
    public var inputEnabled: ParameterPort<Bool>                { port(named: "inputEnabled") }
    public var inputWhenOff: ParameterPort<String>              { port(named: "inputWhenOff") }
    public var inputInterface: ParameterPort<String>            { port(named: "inputInterface") }
    public var inputDestination: ParameterPort<String>          { port(named: "inputDestination") }
    public var inputStartChannel: ParameterPort<Int>            { port(named: "inputStartChannel") }
    public var inputMaxRate: ParameterPort<Float>               { port(named: "inputMaxRate") }
    public var inputPriority: ParameterPort<Int>                { port(named: "inputPriority") }
    public var outputUniverses: NodePort<Int>                   { port(named: "outputUniverses") }

    // MARK: - State (buffers are reused frame to frame)

    private let sender = DMXSender()
    private let presentation = DMXPresentation()
    private var openedInterfaceLabel: String? = nil
    private var interface: DMXNetworkInterface? = nil   // resolved when the socket opens
    private var universeBytes: [UInt8] = []          // universeCount × 512, being built
    private var sentUniverseBytes: [UInt8] = []      // what was last sent
    private var packet: [UInt8] = []
    private var lastSendTime: TimeInterval = -.infinity
    private var sequenceNumbers: [Int: UInt8] = [:]
    /// What the last send went to, for a blackout.
    private var lastSent: (dmxProtocol: DMXProtocol, unicast: in_addr?, interface: DMXNetworkInterface?, firstUniverse: Int, universeCount: Int)? = nil

    override public func deriveSubtitle() -> String? { self.presentation.subtitle }
    override public func deriveStatuses() -> [NodeStatus] { self.presentation.statuses }

    // MARK: - Lifecycle

    override public func enableExecution(renderer: GraphRenderer) throws
    {
        let labels = [DMXNetworkInterface.automaticLabel] + DMXNetworkInterface.available().map(\.label)
        performOnMainAsync { [weak self] in
            (self?.inputInterface.parameter as? StringParameter)?.options = labels
        }
        try super.enableExecution(renderer: renderer)
    }

    override public func stopExecution(renderer: GraphRenderer) throws
    {
        self.releaseOutput()
        self.sender.close()
        self.openedInterfaceLabel = nil
        try super.stopExecution(renderer: renderer)
    }

    // MARK: - Execute

    override public func execute(renderer: GraphRenderer,
                                 executionInfo: GraphExecutionInfo,
                                 renderPassDescriptor: MTLRenderPassDescriptor,
                                 commandBuffer: MTLCommandBuffer)
    throws
    {
        guard self.inputEnabled.value ?? true else
        {
            self.releaseOutput()
            self.present(subtitle: "Off", status: nil)
            return
        }

        // A fresh node stays quiet until something is wired to Channels.
        guard let values = self.inputChannels.value else
        {
            self.present(subtitle: nil, status: nil)
            return
        }

        let address = DMXAddressPorts.address(of: self)
        let firstUniverse = address.firstUniverse
        let startOffset = min(max(self.inputStartChannel.value ?? 1, 1), 512) - 1

        // The socket follows the Interface choice.
        // The socket follows the Interface choice; interfaces are looked up
        // only when it (re)opens, not every frame.
        let interfaceLabel = self.inputInterface.value ?? DMXNetworkInterface.automaticLabel
        if interfaceLabel != self.openedInterfaceLabel
        {
            self.interface = DMXNetworkInterface.resolve(interfaceLabel)
            let bound = interfaceLabel == DMXNetworkInterface.automaticLabel ? nil : self.interface
            self.sender.open(boundInterface: bound, multicastInterface: self.interface)
            self.openedInterfaceLabel = interfaceLabel
        }
        let interface = self.interface

        // Destination: unicast, or the interface's broadcast / multicast.
        let destinationText = (self.inputDestination.value ?? "").trimmingCharacters(in: .whitespaces)
        let unicastAddress = DMXNetworkInterface.address(destinationText)
        if !destinationText.isEmpty && unicastAddress == nil
        {
            self.present(subtitle: nil, status: .error("Destination '\(destinationText)' is not an IPv4 address"))
            return
        }
        if unicastAddress == nil && address.dmxProtocol == .artNet && interface?.broadcast == nil
        {
            self.present(subtitle: nil, status: .warning("No network to broadcast on: connect one, or enter a Destination (127.0.0.1 for this Mac)"))
            return
        }

        // Values → bytes, universe after universe, in a reused buffer.
        let plan = DMXUniversePlan(firstUniverse: firstUniverse, startOffset: startOffset,
                                   channelCount: values.count, lastUniverse: address.dmxProtocol.lastUniverse)
        let byteCount = plan.universeCount * DMXPackets.channelsPerUniverse
        if self.universeBytes.count != byteCount
        {
            self.universeBytes = [UInt8](repeating: 0, count: byteCount)
        }
        else
        {
            for index in self.universeBytes.indices { self.universeBytes[index] = 0 }
        }
        for (valueIndex, value) in values.enumerated()
        {
            let channel = startOffset + valueIndex
            guard channel < byteCount else { break }
            self.universeBytes[channel] = UInt8((min(max(value, 0), 1) * 255).rounded())
        }

        // Send on change (rate-limited), and as a keep-alive.
        let now = executionInfo.timing.systemTime   // wall clock: this paces real network traffic
        let minimumInterval = 1 / TimeInterval(min(max(self.inputMaxRate.value ?? 40, 1), 44))
        let changed = self.universeBytes != self.sentUniverseBytes
        let elapsed = now - self.lastSendTime
        if (changed && elapsed >= minimumInterval) || elapsed >= Self.keepAliveInterval
        {
            for universeIndex in 0..<plan.universeCount
            {
                let universe = firstUniverse + universeIndex
                let channels = self.universeBytes[(universeIndex * 512)..<((universeIndex + 1) * 512)]
                self.send(channels, universe: universe, protocol: address.dmxProtocol, unicast: unicastAddress, interface: interface)
            }
            swap(&self.sentUniverseBytes, &self.universeBytes)
            self.lastSendTime = now
            self.lastSent = (address.dmxProtocol, unicastAddress, interface, firstUniverse, plan.universeCount)
        }
        self.outputUniverses.send(plan.universeCount)

        // Subtitle says what goes where; problems are the status.
        let lastUniverse = firstUniverse + plan.universeCount - 1
        let universes = plan.universeCount == 1 ? address.label(firstUniverse) : "\(address.label(firstUniverse))–\(address.label(lastUniverse))"
        let target = destinationText.isEmpty ? (address.dmxProtocol == .artNet ? "broadcast" : "multicast") : destinationText
        let subtitle = "\(address.dmxProtocol.rawValue) → \(target) · \(universes)"

        var status: NodeStatus? = nil
        if let error = self.sender.lastError
        {
            let hint = error.localizedStandardContains("route") ? ". Check the Interface, or allow Fabric under System Settings › Privacy & Security › Local Network" : ""
            status = .warning("\(address.dmxProtocol.rawValue): \(error)\(hint)")
        }
        else if let reason = plan.dropReason
        {
            status = .warning("\(plan.droppedChannels) channels not sent: \(reason)")
        }
        self.present(subtitle: subtitle, status: status)
    }

    // MARK: - Sending

    private func send(_ channels: ArraySlice<UInt8>, universe: Int, protocol dmxProtocol: DMXProtocol,
                      unicast: in_addr?, interface: DMXNetworkInterface?, options: UInt8 = 0)
    {
        let destination: in_addr?
        switch dmxProtocol
        {
        case .artNet:
            DMXPackets.writeArtDmx(into: &self.packet, portAddress: universe, sequence: self.nextSequence(for: universe), channels: channels)
            destination = unicast ?? interface?.broadcast
        case .sACN:
            DMXPackets.writeSACNData(into: &self.packet, universe: universe, sequence: self.nextSequence(for: universe),
                                     priority: self.inputPriority.value ?? 100, sourceName: "Fabric",
                                     options: options, channels: channels)
            destination = unicast ?? DMXPackets.sACNMulticastGroup(universe: universe)
        }
        if let destination { self.sender.send(self.packet, to: destination, port: dmxProtocol.port) }
    }

    /// Enabled off or stop: Blackout sends zeros (sACN also ends its stream,
    /// three times as E1.31 asks); Hold sends nothing. Once per release.
    private func releaseOutput()
    {
        guard let lastSent = self.lastSent else { return }
        self.lastSent = nil
        self.sentUniverseBytes.removeAll(keepingCapacity: true)
        self.lastSendTime = -.infinity

        guard (WhenOff(rawValue: self.inputWhenOff.value ?? "") ?? .blackout) == .blackout else { return }

        let zeros = [UInt8](repeating: 0, count: DMXPackets.channelsPerUniverse)
        for universeIndex in 0..<lastSent.universeCount
        {
            let universe = lastSent.firstUniverse + universeIndex
            self.send(zeros[...], universe: universe, protocol: lastSent.dmxProtocol,
                      unicast: lastSent.unicast, interface: lastSent.interface)
            if lastSent.dmxProtocol == .sACN
            {
                for _ in 0..<3
                {
                    self.send(zeros[...], universe: universe, protocol: .sACN, unicast: lastSent.unicast,
                              interface: lastSent.interface, options: DMXPackets.sACNStreamTerminatedOption)
                }
            }
        }
    }

    /// Sequence numbers run 1…255 per universe (0 means "unsequenced").
    private func nextSequence(for universe: Int) -> UInt8
    {
        let next = (self.sequenceNumbers[universe] ?? 0) % 255 + 1
        self.sequenceNumbers[universe] = next
        return next
    }

    private func present(subtitle: String?, status: NodeStatus?)
    {
        if self.presentation.update(subtitle: subtitle, status: status) { self.invalidatePresentation() }
    }
}
