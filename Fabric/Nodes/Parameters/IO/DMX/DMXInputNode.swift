//
//  DMXInputNode.swift
//  Fabric
//
//  Receives one DMX universe over Art-Net or sACN from a lighting desk or app,
//  and outputs its channels as 0…1 values, so desk faders can drive Fabric.
//

import Foundation
import Satin
import Metal

public class DMXInputNode: Node
{
    override public class var name: String { "DMX Input" }
    override public class var nodeType: Node.NodeType { .Parameter(parameterType: .IO) }
    // Provider + TimeBase: checks for new data every frame.
    override public class var nodeExecutionMode: Node.ExecutionMode { .Provider }
    override public class var nodeTimeMode: Node.TimeMode { .TimeBase }
    override public class var nodeDescription: String {
        "Receives a DMX universe from a lighting desk or app over Art-Net or sACN (E1.31) and outputs its channels as 0–1 values (0–255 ÷ 255), from Start Channel for Channel Count channels. Pick one with Array Value at Index, or feed the whole list on. Art-Net: the desk sees Fabric as a node named Node Name and can send to it directly. sACN: with several sources on one universe the highest priority wins. Receiving is true while data keeps arriving."
    }

    /// No new data for this long counts as stopped.
    private static let receivingTimeout: TimeInterval = 2

    override public class func registerPorts() -> [(name: String, port: Port)]
    {
        super.registerPorts() +
        [
            ("inputEnabled", ParameterPort(parameter: BoolParameter("Enabled", true, .toggle, "Listen for DMX"))),
        ]
        + DMXAddressPorts.ports(universeHelp: "Art-Net: 0–15 within the Sub-Net (Net:Sub-Net:Universe). sACN: 1–63999 (0 is read as 1)")
        +
        [
            ("inputStartChannel", ParameterPort(parameter: IntParameter("Start Channel", 1, 1, 512, .inputfield, "First channel to output"))),
            ("inputChannelCount", ParameterPort(parameter: IntParameter("Channel Count", 512, 1, 512, .inputfield, "How many channels to output"))),
            ("inputNodeName", ParameterPort(parameter: StringParameter("Node Name", "Fabric", .inputfield, "Art-Net: the name lighting desks show for this node"))),
            ("inputAnswerPolls", ParameterPort(parameter: BoolParameter("Answer Polls", true, .toggle, "Art-Net: reply to desks' discovery polls so Fabric appears in their node list"))),

            ("outputChannels", NodePort<ContiguousArray<Float>>(name: "Channels", kind: .Outlet, description: "Channel values 0–1, from Start Channel on")),
            ("outputReceiving", NodePort<Bool>(name: "Receiving", kind: .Outlet, description: "True while data keeps arriving")),
            ("outputSource", NodePort<String>(name: "Source", kind: .Outlet, description: "IP address of the sender")),
            ("outputPackets", NodePort<Int>(name: "Packets", kind: .Outlet, description: "Packets received for this universe")),
        ]
    }

    public var inputEnabled: ParameterPort<Bool>                 { port(named: "inputEnabled") }
    public var inputStartChannel: ParameterPort<Int>             { port(named: "inputStartChannel") }
    public var inputChannelCount: ParameterPort<Int>             { port(named: "inputChannelCount") }
    public var inputNodeName: ParameterPort<String>              { port(named: "inputNodeName") }
    public var inputAnswerPolls: ParameterPort<Bool>             { port(named: "inputAnswerPolls") }
    public var outputChannels: NodePort<ContiguousArray<Float>>  { port(named: "outputChannels") }
    public var outputReceiving: NodePort<Bool>                   { port(named: "outputReceiving") }
    public var outputSource: NodePort<String>                    { port(named: "outputSource") }
    public var outputPackets: NodePort<Int>                      { port(named: "outputPackets") }

    // MARK: - State

    /// This node's key in the shared receiver.
    private let subscriptionID = UUID()
    private let presentation = DMXPresentation()
    private var subscribedProtocol: DMXProtocol? = nil
    private var subscription: DMXReceiver.Subscription? = nil
    private var lastPacketCount = -1
    private var lastPacketTime: TimeInterval = -.infinity   // frame clock
    private var lastWindow: (start: Int, count: Int)? = nil
    private var wasReceiving: Bool? = nil
    private var lastSource = ""
    private var channels = ContiguousArray<Float>()   // reused frame to frame

    override public func deriveSubtitle() -> String? { self.presentation.subtitle }
    override public func deriveStatuses() -> [NodeStatus] { self.presentation.statuses }

    // MARK: - Lifecycle

    override public func startExecution(renderer: GraphRenderer) throws
    {
        if self.inputEnabled.value ?? true { self.subscribe(isReceiving: false) }
        try super.startExecution(renderer: renderer)
    }

    override public func stopExecution(renderer: GraphRenderer) throws
    {
        self.unsubscribe()
        try super.stopExecution(renderer: renderer)
    }

    /// Subscribes with the current settings, or updates the subscription.
    private func subscribe(isReceiving: Bool)
    {
        let address = DMXAddressPorts.address(of: self)
        let answersPolls = address.dmxProtocol == .artNet && (self.inputAnswerPolls.value ?? true)
        let subscription = DMXReceiver.Subscription(universe: address.firstUniverse,
                                                    pollName: answersPolls ? (self.inputNodeName.value ?? "Fabric") : nil,
                                                    isReceiving: isReceiving)
        if self.subscribedProtocol != address.dmxProtocol { self.unsubscribe() }
        guard subscription != self.subscription else { return }

        if subscription.universe != self.subscription?.universe { self.lastPacketCount = -1 }
        DMXReceiver.shared(for: address.dmxProtocol).subscribe(self.subscriptionID, subscription)
        self.subscribedProtocol = address.dmxProtocol
        self.subscription = subscription
    }

    private func unsubscribe()
    {
        if let subscribedProtocol = self.subscribedProtocol
        {
            DMXReceiver.shared(for: subscribedProtocol).unsubscribe(self.subscriptionID)
        }
        self.subscribedProtocol = nil
        self.subscription = nil
        self.lastPacketCount = -1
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
            self.unsubscribe()
            self.present(subtitle: "Off", status: nil)
            return
        }

        let now = executionInfo.timing.systemTime
        let isReceiving = now - self.lastPacketTime < Self.receivingTimeout
        self.subscribe(isReceiving: isReceiving)

        let address = DMXAddressPorts.address(of: self)
        let universe = address.firstUniverse
        let receiver = DMXReceiver.shared(for: address.dmxProtocol)
        let data = receiver.data(universe: universe)

        // Channels, when new data arrived or the window changed.
        let start = min(max(self.inputStartChannel.value ?? 1, 1), 512) - 1
        let count = min(max(self.inputChannelCount.value ?? 512, 1), 512 - start)
        let windowChanged = self.lastWindow.map { $0.start != start || $0.count != count } ?? true
        if let data, data.packetCount != self.lastPacketCount || windowChanged
        {
            if data.packetCount != self.lastPacketCount { self.lastPacketTime = now }
            self.lastPacketCount = data.packetCount
            self.lastWindow = (start, count)
            self.channels.removeAll(keepingCapacity: true)
            for value in data.channels[start..<(start + count)] { self.channels.append(Float(value) / 255) }
            self.outputChannels.send(self.channels)
            self.outputPackets.send(data.packetCount)
            if data.source != self.lastSource
            {
                self.lastSource = data.source
                self.outputSource.send(data.source)
            }
        }

        if isReceiving != self.wasReceiving
        {
            self.wasReceiving = isReceiving
            self.outputReceiving.send(isReceiving)
        }

        let label = address.label(universe)
        let subtitle = isReceiving && data != nil
            ? "\(address.dmxProtocol.rawValue) \(label) from \(self.lastSource)"
            : "Listening: \(address.dmxProtocol.rawValue) \(label)"
        self.present(subtitle: subtitle, status: receiver.lastError.map { .error($0) })
    }

    private func present(subtitle: String?, status: NodeStatus?)
    {
        if self.presentation.update(subtitle: subtitle, status: status) { self.invalidatePresentation() }
    }
}
