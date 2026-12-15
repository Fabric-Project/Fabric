//
//  DMXInputNode.swift
//  Fabric
//
//  Receives one DMX universe over Art-Net or sACN (e.g. from a lighting desk)
//  and outputs its channels as 0…1 values, so desk faders can drive Fabric.
//  Answers Art-Net polls so the desk lists Fabric as a node.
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
        "Receives a DMX universe from a lighting desk or app over Art-Net or sACN (E1.31) and outputs its channels as 0–1 values (0–255 ÷ 255), from Start Channel for Channel Count channels. Pick one with Array Value at Index, or feed the whole list on. Art-Net: the desk sees Fabric as a node named Node Name and can send to it directly. Receiving is true while data keeps arriving."
    }

    /// Data older than this counts as stopped.
    private static let receivingTimeout: TimeInterval = 2

    override public class func registerPorts() -> [(name: String, port: Port)]
    {
        super.registerPorts() +
        [
            ("inputEnabled", ParameterPort(parameter: BoolParameter("Enabled", true, .toggle, "Listen for DMX"))),
            ("inputProtocol", ParameterPort(parameter: StringParameter("Protocol", DMXProtocol.artNet.rawValue, DMXProtocol.allCases.map(\.rawValue), .dropdown, "Art-Net (UDP 6454) or sACN / E1.31 (UDP 5568)"))),
            ("inputNet", ParameterPort(parameter: IntParameter("Net", 0, 0, 127, .inputfield, "Art-Net Net (0–127). Ignored by sACN"))),
            ("inputSubNet", ParameterPort(parameter: IntParameter("Sub-Net", 0, 0, 15, .inputfield, "Art-Net Sub-Net (0–15). Ignored by sACN"))),
            ("inputUniverse", ParameterPort(parameter: IntParameter("Universe", 0, 0, 63999, .inputfield, "Art-Net: 0–15 within the Sub-Net (Net:Sub-Net:Universe). sACN: 1–63999 (0 is read as 1)"))),
            ("inputStartChannel", ParameterPort(parameter: IntParameter("Start Channel", 1, 1, 512, .inputfield, "First channel to output"))),
            ("inputChannelCount", ParameterPort(parameter: IntParameter("Channel Count", 512, 1, 512, .inputfield, "How many channels to output"))),
            ("inputNodeName", ParameterPort(parameter: StringParameter("Node Name", "Fabric", .inputfield, "Art-Net: the name lighting desks show for this node"))),
            ("inputAnswerPolls", ParameterPort(parameter: BoolParameter("Answer Polls", true, .toggle, "Art-Net: reply to desks' discovery polls so Fabric appears in their node list"))),

            ("outputChannels", NodePort<ContiguousArray<Float>>(name: "Channels", kind: .Outlet, description: "Channel values 0–1, from Start Channel on")),
            ("outputReceiving", NodePort<Bool>(name: "Receiving", kind: .Outlet, description: "True while data keeps arriving")),
            ("outputSource", NodePort<String>(name: "Source", kind: .Outlet, description: "IP address of the sender")),
            ("outputPackets", NodePort<Int>(name: "Packets", kind: .Outlet, description: "Packets received for this universe")),
            ("outputStatus", NodePort<String>(name: "Status", kind: .Outlet, description: "What is being received, or why not")),
        ]
    }

    public var inputEnabled: ParameterPort<Bool>                 { port(named: "inputEnabled") }
    public var inputProtocol: ParameterPort<String>              { port(named: "inputProtocol") }
    public var inputNet: ParameterPort<Int>                      { port(named: "inputNet") }
    public var inputSubNet: ParameterPort<Int>                   { port(named: "inputSubNet") }
    public var inputUniverse: ParameterPort<Int>                 { port(named: "inputUniverse") }
    public var inputStartChannel: ParameterPort<Int>             { port(named: "inputStartChannel") }
    public var inputChannelCount: ParameterPort<Int>             { port(named: "inputChannelCount") }
    public var inputNodeName: ParameterPort<String>              { port(named: "inputNodeName") }
    public var inputAnswerPolls: ParameterPort<Bool>             { port(named: "inputAnswerPolls") }
    public var outputChannels: NodePort<ContiguousArray<Float>>  { port(named: "outputChannels") }
    public var outputReceiving: NodePort<Bool>                   { port(named: "outputReceiving") }
    public var outputSource: NodePort<String>                    { port(named: "outputSource") }
    public var outputPackets: NodePort<Int>                      { port(named: "outputPackets") }
    public var outputStatus: NodePort<String>                    { port(named: "outputStatus") }

    // MARK: - State

    private var lastPacketCount = -1
    private var lastWindow: (start: Int, count: Int)? = nil
    private var wasReceiving: Bool? = nil
    private var lastSource = ""
    private var lastStatus = ""
    private var listeningKey: String? = nil
    private var channels = ContiguousArray<Float>()   // reused frame to frame
    private var problem: NodeStatus? = nil
    {
        didSet { if problem != oldValue { invalidatePresentation() } }
    }

    override public func deriveStatuses() -> [NodeStatus] { problem.map { [$0] } ?? [] }

    override public func stopExecution(renderer: GraphRenderer) throws
    {
        DMXReceiver.artNet.advertise(nil)
        self.lastPacketCount = -1
        self.listeningKey = nil
        try super.stopExecution(renderer: renderer)
    }

    override public func execute(renderer: GraphRenderer,
                                 executionInfo: GraphExecutionInfo,
                                 renderPassDescriptor: MTLRenderPassDescriptor,
                                 commandBuffer: MTLCommandBuffer)
    throws
    {
        let dmxProtocol = DMXProtocol(rawValue: self.inputProtocol.value ?? "") ?? .artNet
        guard self.inputEnabled.value ?? true else
        {
            if dmxProtocol == .artNet { DMXReceiver.artNet.advertise(nil) }
            self.publishStatus("Off")
            return
        }

        // The universe to read: Art-Net Port-Address, or sACN universe.
        let universeSetting = max(self.inputUniverse.value ?? 0, 0)
        let universe: Int
        switch dmxProtocol
        {
        case .artNet:
            universe = DMXPackets.artNetPortAddress(net: self.inputNet.value ?? 0, subNet: self.inputSubNet.value ?? 0, universe: universeSetting)
        case .sACN:
            universe = min(max(universeSetting, 1), 63999)
        }

        let receiver = DMXReceiver.shared(for: dmxProtocol)
        let key = "\(dmxProtocol.rawValue):\(universe)"
        if key != self.listeningKey
        {
            receiver.listen(universe: universe)
            self.listeningKey = key
            self.lastPacketCount = -1
        }

        let data = receiver.data(universe: universe)
        let isReceiving = data.map { Date().timeIntervalSince($0.receivedAt) < Self.receivingTimeout } ?? false

        if dmxProtocol == .artNet
        {
            let answersPolls = self.inputAnswerPolls.value ?? true
            DMXReceiver.artNet.advertise(answersPolls
                ? DMXReceiver.Advertisement(portAddress: universe, shortName: self.inputNodeName.value ?? "Fabric", isReceiving: isReceiving)
                : nil)
        }

        // Channels, when new data arrived or the window changed.
        let start = min(max(self.inputStartChannel.value ?? 1, 1), 512) - 1
        let count = min(max(self.inputChannelCount.value ?? 512, 1), 512 - start)
        let windowChanged = self.lastWindow.map { $0.start != start || $0.count != count } ?? true
        if let data, data.packetCount != self.lastPacketCount || windowChanged
        {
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

        // Status.
        let universeLabel = dmxProtocol == .artNet ? DMXPackets.artNetLabel(portAddress: universe) : "\(universe)"
        self.problem = receiver.lastError.map { .error($0) }
        if let error = receiver.lastError
        {
            self.publishStatus(error)
        }
        else if isReceiving, let data
        {
            self.publishStatus("\(dmxProtocol.rawValue) universe \(universeLabel) from \(data.source)")
        }
        else
        {
            self.publishStatus("Listening for \(dmxProtocol.rawValue) universe \(universeLabel) (UDP \(dmxProtocol.port))…")
        }
    }

    private func publishStatus(_ status: String)
    {
        guard status != self.lastStatus else { return }
        self.lastStatus = status
        self.outputStatus.send(status)
    }
}
