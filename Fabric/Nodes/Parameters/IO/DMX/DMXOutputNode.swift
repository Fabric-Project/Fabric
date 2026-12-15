//
//  DMXOutputNode.swift
//  Fabric
//
//  Sends channel values (0…1) to lights over Art-Net or sACN. Values past
//  channel 512 continue in the following universes, so one Pixel Map can
//  drive several universes from one node.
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
        "Sends DMX to lights over the network with Art-Net or sACN (E1.31). Channels are 0–1 values (from Pixel Map, DMX Fixture or anything else), placed from Start Channel of the first universe (Art-Net: Net:Sub-Net:Universe; sACN: Universe); past channel 512 they continue in the next universes. Destination: the light or node's IP for unicast, or empty for Art-Net broadcast (255.255.255.255) or sACN multicast. Sends when values change, up to Max Rate, and repeats once a second so receivers don't time out."
    }

    /// Most universes one node sends.
    private static let maximumUniverses = 64
    /// Receivers drop a source that goes quiet; resend at least this often.
    private static let keepAliveInterval: TimeInterval = 1.0

    override public class func registerPorts() -> [(name: String, port: Port)]
    {
        super.registerPorts() +
        [
            ("inputChannels", NodePort<ContiguousArray<Float>>(name: "Channels", kind: .Inlet, description: "Channel values, 0–1 (sent as 0–255), in order from Start Channel")),
            ("inputEnabled", ParameterPort(parameter: BoolParameter("Enabled", true, .toggle, "Send DMX. Off: stop sending (most lights hold their last values)"))),
            ("inputProtocol", ParameterPort(parameter: StringParameter("Protocol", DMXProtocol.artNet.rawValue, DMXProtocol.allCases.map(\.rawValue), .dropdown, "Art-Net or sACN (E1.31): whichever the lighting node or desk expects"))),
            ("inputDestination", ParameterPort(parameter: StringParameter("Destination", "", .inputfield, "IPv4 address of the node or light (unicast, most reliable). Empty: Art-Net broadcasts to 255.255.255.255, sACN uses its multicast group"))),
            ("inputNet", ParameterPort(parameter: IntParameter("Net", 0, 0, 127, .inputfield, "Art-Net Net (0–127), the first number of Net:Sub-Net:Universe. Ignored by sACN"))),
            ("inputSubNet", ParameterPort(parameter: IntParameter("Sub-Net", 0, 0, 15, .inputfield, "Art-Net Sub-Net (0–15), the middle number of Net:Sub-Net:Universe. Ignored by sACN"))),
            ("inputUniverse", ParameterPort(parameter: IntParameter("Universe", 0, 0, 63999, .inputfield, "First universe. Art-Net: 0–15 within the Sub-Net (higher values carry into the next Sub-Net). sACN: 1–63999 (0 is sent as 1)"))),
            ("inputStartChannel", ParameterPort(parameter: IntParameter("Start Channel", 1, 1, 512, .inputfield, "DMX address of the first value in the first universe"))),
            ("inputMaxRate", ParameterPort(parameter: FloatParameter("Max Rate", 40.0, 1.0, 44.0, .inputfield, "Most packets per second per universe (DMX itself runs at about 44)"))),
            ("inputPriority", ParameterPort(parameter: IntParameter("Priority", 100, 0, 200, .inputfield, "sACN: when several sources send the same universe, the highest priority wins"))),
            ("outputUniverses", NodePort<Int>(name: "Universes", kind: .Outlet, description: "Universes being sent")),
            ("outputStatus", NodePort<String>(name: "Status", kind: .Outlet, description: "What is being sent, or the last network error")),
        ]
    }

    public var inputChannels: NodePort<ContiguousArray<Float>>  { port(named: "inputChannels") }
    public var inputEnabled: ParameterPort<Bool>                { port(named: "inputEnabled") }
    public var inputProtocol: ParameterPort<String>             { port(named: "inputProtocol") }
    public var inputDestination: ParameterPort<String>          { port(named: "inputDestination") }
    public var inputNet: ParameterPort<Int>                     { port(named: "inputNet") }
    public var inputSubNet: ParameterPort<Int>                  { port(named: "inputSubNet") }
    public var inputUniverse: ParameterPort<Int>                { port(named: "inputUniverse") }
    public var inputStartChannel: ParameterPort<Int>            { port(named: "inputStartChannel") }
    public var inputMaxRate: ParameterPort<Float>               { port(named: "inputMaxRate") }
    public var inputPriority: ParameterPort<Int>                { port(named: "inputPriority") }
    public var outputUniverses: NodePort<Int>                   { port(named: "outputUniverses") }
    public var outputStatus: NodePort<String>                   { port(named: "outputStatus") }

    // MARK: - State (buffers are reused frame to frame)

    private var universeBytes: [UInt8] = []          // universeCount × 512, being built
    private var sentUniverseBytes: [UInt8] = []      // what was last sent
    private var packet: [UInt8] = []
    private var lastSendTime: TimeInterval = -.infinity
    private var sequenceNumbers: [Int: UInt8] = [:]
    private var lastStatus = ""
    private var problem: NodeStatus? = nil
    {
        didSet { if problem != oldValue { invalidatePresentation() } }
    }

    override public func deriveStatuses() -> [NodeStatus] { problem.map { [$0] } ?? [] }

    override public func stopExecution(renderer: GraphRenderer) throws
    {
        self.sentUniverseBytes.removeAll(keepingCapacity: true)
        self.lastSendTime = -.infinity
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
            self.problem = nil
            self.publishStatus("Off")
            return
        }

        let dmxProtocol = DMXProtocol(rawValue: self.inputProtocol.value ?? "") ?? .artNet
        let universeSetting = max(self.inputUniverse.value ?? 0, 0)
        let firstUniverse = dmxProtocol == .artNet
            ? DMXPackets.artNetPortAddress(net: self.inputNet.value ?? 0, subNet: self.inputSubNet.value ?? 0, universe: universeSetting)
            : max(universeSetting, 1)
        let startOffset = min(max(self.inputStartChannel.value ?? 1, 1), 512) - 1

        // Destination: unicast, or the protocol's broadcast / multicast.
        let destinationText = (self.inputDestination.value ?? "").trimmingCharacters(in: .whitespaces)
        var unicastAddress: in_addr? = nil
        if !destinationText.isEmpty
        {
            guard let parsedAddress = DMXSender.address(destinationText) else
            {
                self.problem = .error("Destination '\(destinationText)' is not an IPv4 address")
                self.publishStatus(self.problem?.message ?? "")
                return
            }
            unicastAddress = parsedAddress
        }

        // Values → bytes, universe after universe, in a reused buffer.
        let values = self.inputChannels.value ?? []
        let universeCount = min(max(1, (startOffset + values.count + 511) / 512), Self.maximumUniverses)
        let byteCount = universeCount * DMXPackets.channelsPerUniverse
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
        let now = executionInfo.timing.systemTime   // wall clock: this times real network traffic
        let minimumInterval = 1 / TimeInterval(min(max(self.inputMaxRate.value ?? 40, 1), 44))
        let changed = self.universeBytes != self.sentUniverseBytes
        let elapsed = now - self.lastSendTime
        guard (changed && elapsed >= minimumInterval) || elapsed >= Self.keepAliveInterval else
        {
            self.outputUniverses.send(universeCount)
            return
        }

        let priority = self.inputPriority.value ?? 100
        for universeIndex in 0..<universeCount
        {
            let universe = firstUniverse + universeIndex
            let channels = self.universeBytes[(universeIndex * 512)..<((universeIndex + 1) * 512)]
            let address: in_addr?
            switch dmxProtocol
            {
            case .artNet:
                guard universe <= 32767 else { continue }
                DMXPackets.writeArtDmx(into: &self.packet, portAddress: universe, sequence: self.nextSequence(for: universe), channels: channels)
                address = unicastAddress ?? DMXSender.address("255.255.255.255")
            case .sACN:
                guard universe <= 63999 else { continue }
                DMXPackets.writeSACNData(into: &self.packet, universe: universe, sequence: self.nextSequence(for: universe),
                                         priority: priority, sourceName: "Fabric", channels: channels)
                address = unicastAddress ?? DMXSender.address(DMXPackets.sACNMulticastAddress(universe: universe))
            }
            if let address { DMXSender.shared.send(self.packet, to: address, port: dmxProtocol.port) }
        }
        swap(&self.sentUniverseBytes, &self.universeBytes)
        self.lastSendTime = now
        self.outputUniverses.send(universeCount)

        // Status: a send error is a warning on the node; otherwise say what goes where.
        if let error = DMXSender.shared.lastError
        {
            let hint = error.localizedStandardContains("route") ? ". Allow Fabric under System Settings → Privacy & Security → Local Network" : ""
            self.problem = .warning("\(dmxProtocol.rawValue): \(error)\(hint)")
            self.publishStatus(self.problem?.message ?? "")
        }
        else
        {
            self.problem = nil
            let lastUniverse = firstUniverse + universeCount - 1
            let label: (Int) -> String = { dmxProtocol == .artNet ? DMXPackets.artNetLabel(portAddress: $0) : "\($0)" }
            let universes = universeCount == 1 ? "universe \(label(firstUniverse))" : "universes \(label(firstUniverse))–\(label(lastUniverse))"
            let target = destinationText.isEmpty ? (dmxProtocol == .artNet ? "broadcast" : "multicast") : destinationText
            self.publishStatus("\(dmxProtocol.rawValue) → \(target), \(universes), \(values.count) channels")
        }
    }

    /// Sequence numbers run 1…255 per universe (0 means "unsequenced").
    private func nextSequence(for universe: Int) -> UInt8
    {
        let next = (self.sequenceNumbers[universe] ?? 0) % 255 + 1
        self.sequenceNumbers[universe] = next
        return next
    }

    private func publishStatus(_ status: String)
    {
        guard status != self.lastStatus else { return }
        self.lastStatus = status
        self.outputStatus.send(status)
    }
}
