//
//  OSCReceiveNode.swift
//  Fabric
//
//  Created by Anton Marini / Claude Code on 1/25/26.
//

import Foundation
import SwiftUI
import Metal
internal import OSCKit
import Satin
import simd
import Synchronization
import os

// MARK: - OSC Address Binding

/// Represents a configured OSC address to listen for
public struct OSCAddressBinding: Codable, Equatable, Identifiable, Sendable
{
    public let id: UUID
    public var address: String
    public var dataType: OSCDataType

    public init(address: String = "/example", dataType: OSCDataType = .float)
    {
        self.id = UUID()
        self.address = address
        self.dataType = dataType
    }

    public init(id: UUID, address: String, dataType: OSCDataType)
    {
        self.id = id
        self.address = address
        self.dataType = dataType
    }
}

public enum OSCDataType: String, Codable, CaseIterable, Sendable
{
    case float = "Float"
    case int = "Int"
    case string = "String"
    case bool = "Bool"

    var portType: Any.Type
    {
        switch self
        {
        case .float: return Float.self
        case .int: return Int.self
        case .string: return String.self
        case .bool: return Bool.self
        }
    }
}

// MARK: - Settings

/// The settings of an OSC Receive node: the port it listens on and the
/// addresses it hands out, one output each.
public struct OSCReceiveSettings: NodeSettings
{
    public var listenPort: UInt16
    public var addressBindings: [OSCAddressBinding]

    public init(listenPort: UInt16, addressBindings: [OSCAddressBinding])
    {
        self.listenPort = listenPort
        self.addressBindings = addressBindings
    }
}

// MARK: - Settings View

struct OSCAddressConfigView: View
{
    @Bindable var model: OSCReceiveNode.SettingsModel
    let bindingID: UUID

    private var bindingIndex: Int?
    {
        model.addressBindings.firstIndex(where: { $0.id == bindingID })
    }

    var body: some View
    {
        if let index = bindingIndex
        {
            HStack
            {
                TextField("Address", text: Binding(
                    get: { model.addressBindings[index].address },
                    set: { newValue in
                        model.addressBindings[index].address = newValue
                    }
                ))
                .textFieldStyle(RoundedBorderTextFieldStyle())
                .font(.system(size: 10))

                Picker("", selection: Binding(
                    get: { model.addressBindings[index].dataType },
                    set: { newValue in
                        model.addressBindings[index].dataType = newValue
                    }
                ))
                {
                    ForEach(OSCDataType.allCases, id: \.self) { type in
                        Text(type.rawValue).tag(type)
                    }
                }
                .pickerStyle(.menu)
                .frame(width: 80)

                Button(action: {
                    model.removeAddressBinding(id: bindingID)
                }) {
                    Image(systemName: "minus.circle")
                }
                .buttonStyle(.borderless)
            }
        }
    }
}

struct OSCReceiveNodeView: View
{
    @Bindable var model: OSCReceiveNode.SettingsModel

    var body: some View
    {
        VStack(alignment: .leading, spacing: 8)
        {
            Text("OSC Receive Configuration")
                .font(.system(size: 10))
                .bold()

            HStack
            {
                Text("Port:")
                    .font(.system(size: 10))

                TextField("Port", value: $model.listenPort, format: .number)
                    .textFieldStyle(RoundedBorderTextFieldStyle())
                    .font(.system(size: 10))
                    .frame(width: 80)

                Spacer()
            }

            if let serverStatus = model.serverStatus
            {
                HStack
                {
                    NodeStatusMessageView(status: serverStatus)

                    Spacer()

                    Button("Retry")
                    {
                        model.retryServer()
                    }
                    .controlSize(.small)
                }
            }

            Divider()

            Text("Address Bindings:")
                .font(.system(size: 10))

            ScrollView
            {
                VStack(alignment: .leading, spacing: 4)
                {
                    ForEach(model.addressBindings) { binding in
                        OSCAddressConfigView(model: model, bindingID: binding.id)
                    }
                }
            }
            .frame(maxHeight: 150)

            HStack
            {
                Spacer()

                Button("+")
                {
                    model.addAddressBinding()
                }
                .controlSize(.small)

                Spacer()
            }

            Spacer()
        }
        .padding(4)
    }
}

// MARK: - OSC Receive Node

public class OSCReceiveNode: Node
{
    fileprivate static let log = Logger(subsystem: "graphics.fabric", category: "OSCReceiveNode")

    override public static var name: String { "OSC Receive" }
    override public static var nodeType: Node.NodeType { .Parameter(parameterType: .IO) }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Provider }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String { "Receive OSC messages and output values" }

    // MARK: - Codable

    private enum OSCReceiveCodingKeys: String, CodingKey
    {
        case listenPort
        case addressBindings
    }

    public required init(from decoder: any Decoder) throws
    {
        try super.init(from: decoder)

        let container = try decoder.container(keyedBy: OSCReceiveCodingKeys.self)

        self.listenPort = try container.decodeIfPresent(UInt16.self, forKey: .listenPort) ?? 9000
        let decodedBindings = try container.decodeIfPresent([OSCAddressBinding].self, forKey: .addressBindings)
        self.addressBindings = decodedBindings ?? []

        // Rebuild ports based on restored bindings
        self.rebuildPorts()
    }

    override public var settings: (any NodeSettings)?
    {
        OSCReceiveSettings(listenPort: listenPort, addressBindings: addressBindings)
    }

    override public func apply(_ settings: any NodeSettings)
    {
        guard let settings = settings as? OSCReceiveSettings else { return }
        // Setting the port restarts a running listener.
        if settings.listenPort != listenPort { listenPort = settings.listenPort }
        if settings.addressBindings != addressBindings { addressBindings = settings.addressBindings }
        super.apply(settings)
    }

    public required init(context: Context)
    {
        super.init(context: context)
    }

    public convenience init(context: Context, listenPort: UInt16, addressBindings: [OSCAddressBinding] = [])
    {
        self.init(context: context)
        self.listenPort = listenPort
        self.addressBindings = addressBindings
        self.rebuildPorts()
    }

    public convenience init(context: Context, settings: OSCReceiveSettings)
    {
        self.init(context: context, listenPort: settings.listenPort, addressBindings: settings.addressBindings)
    }

    // MARK: - Properties

    fileprivate var listenPort: UInt16 = 9000
    {
        didSet
        {
            updateServer()
            performOnMainAsync { [weak self] in self?._settingsModelStorage?.refreshFromNode() }
        }
    }

    fileprivate var addressBindings: [OSCAddressBinding] = []
    {
        didSet
        {
            self.rebuildPorts()
            performOnMainAsync { [weak self] in self?._settingsModelStorage?.refreshFromNode() }
        }
    }

    private var oscServer: OSCServer?
    /// Whether the node is started. It listens only while started.
    private var isRunning = false

    /// Set while the node is started but its server is not running. Worded
    /// once, in updateServer(): the glyph, the settings view and the log say
    /// the same thing.
    fileprivate var serverStatus: NodeStatus?
    {
        didSet
        {
            guard serverStatus != oldValue else { return }
            performOnMainSync { _settingsModelStorage?.serverStatus = serverStatus }
            self.invalidatePresentation()
        }
    }

    override public func deriveStatuses() -> [NodeStatus] { serverStatus.map { [$0] } ?? [] }

    // Latest value for each address: written on the main queue, read by execute on the render thread.
    private let latestValues = Mutex<[String: Any]>([:])

    // MARK: - Settings View

    override public func providesSettingsView() -> Bool { true }

    override public func settingsView() -> AnyView
    {
        performOnMainSync
        {
            if _settingsModelStorage == nil { _settingsModelStorage = SettingsModel(node: self) }
            return AnyView(OSCReceiveNodeView(model: _settingsModelStorage!))
        }
    }

    override public var settingsSize: SettingsViewSize { .Medium }

    // MARK: - Settings Model

    @MainActor
    @Observable final class SettingsModel
    {
        var listenPort: UInt16
        {
            didSet
            {
                guard let node, listenPort != node.listenPort else { return }
                node.setSettings(OSCReceiveSettings(listenPort: listenPort, addressBindings: node.addressBindings))
            }
        }
        var addressBindings: [OSCAddressBinding]
        {
            didSet
            {
                guard let node, addressBindings != node.addressBindings else { return }
                node.setSettings(OSCReceiveSettings(listenPort: node.listenPort, addressBindings: addressBindings))
            }
        }
        /// Why the server is not running although the node is started, or nil.
        var serverStatus: NodeStatus?
        private weak var node: OSCReceiveNode?

        init(node: OSCReceiveNode)
        {
            self.node = node
            self.listenPort = node.listenPort
            self.addressBindings = node.addressBindings
            self.serverStatus = node.serverStatus
        }

        func refreshFromNode()
        {
            guard let node else { return }
            if listenPort != node.listenPort { listenPort = node.listenPort }
            if addressBindings != node.addressBindings { addressBindings = node.addressBindings }
        }

        func retryServer() { node?.updateServer() }
        func addAddressBinding() { node?.addAddressBinding() }
        func removeAddressBinding(id: UUID) { node?.removeAddressBinding(id: id) }
    }

    private var _settingsModelStorage: SettingsModel? = nil

    // MARK: - Lifecycle

    // The node listens while started. The server is main-thread state, as the
    // settings view changes the port, so lifecycle calls, which can run on the
    // render thread, hand over to main with performOnMainAsync, which keeps
    // them in order.
    public override func startExecution(renderer: GraphRenderer)
    throws
    {
        performOnMainAsync {
            self.isRunning = true
            self.updateServer()
        }
        try super.startExecution(renderer: renderer)
    }

    public override func stopExecution(renderer: GraphRenderer)
    throws
    {
        // The closure holds the node: a deleted node's server must still stop.
        performOnMainAsync {
            self.isRunning = false
            self.updateServer()
        }
        try super.stopExecution(renderer: renderer)
    }

    // MARK: - Execution

    override public func execute(renderer:GraphRenderer,
                                 executionInfo:GraphExecutionInfo,
                                 renderPassDescriptor: MTLRenderPassDescriptor,
                                 commandBuffer: MTLCommandBuffer)
    throws
    {
        let currentValues = latestValues.withLock { $0 }

        // Send latest values to ports
        for binding in addressBindings
        {
            let portName = portNameForAddress(binding.address)
            guard let value = currentValues[binding.address] else { continue }

            switch binding.dataType
            {
            case .float:
                if let port = self.findPort(named: portName) as? NodePort<Float>,
                   let floatValue = value as? Float
                {
                    port.send(floatValue)
                }

            case .int:
                if let port = self.findPort(named: portName) as? NodePort<Int>,
                   let intValue = value as? Int
                {
                    // Convert to Float for now since we commonly use Float ports
                    port.send(intValue)
                }

            case .string:
                if let port = self.findPort(named: portName) as? NodePort<String>,
                   let stringValue = value as? String
                {
                    port.send(stringValue)
                }

            case .bool:
                if let port = self.findPort(named: portName) as? NodePort<Bool>,
                   let boolValue = value as? Bool
                {
                    port.send(boolValue)
                }
            }
        }
    }

    // MARK: - OSC Server Management

    /// Replaces any server with one on the current port, if the node is started.
    /// A server that cannot start, as when its port is taken, is reported in the
    /// node's status rather than thrown: a throw from start fails the renderer's
    /// whole start. Changing the port, or Retry in settings, tries again.
    fileprivate func updateServer()
    {
        oscServer?.stop()
        oscServer = nil

        guard isRunning else
        {
            serverStatus = nil
            return
        }

        // Handling reads the address bindings the settings view owns.
        let server = OSCServer(port: listenPort, queue: .main) { [weak self] message, _, _, _ in
            self?.handleOSCMessage(message)
        }
        do
        {
            try server.start()
            oscServer = server
            serverStatus = nil
        }
        catch
        {
            let status = NodeStatus.error("Cannot listen on port \(listenPort): \(error.localizedDescription)")
            Self.log.error("\(status.message, privacy: .public)")
            serverStatus = status
        }
    }

    private func handleOSCMessage(_ message: OSCMessage)
    {
        let address = message.addressPattern.stringValue

        // Check if we're listening for this address
        guard let binding = addressBindings.first(where: { $0.address == address }) else { return }

        // Extract the first argument value based on expected type
        guard let firstArg = message.values.first else { return }

        switch binding.dataType
        {
        case .float:
            if let value = firstArg as? Float
            {
                latestValues.withLock { $0[address] = value }
            }
            else if let value = firstArg as? Double
            {
                latestValues.withLock { $0[address] = Float(value) }
            }

        case .int:
            if let value = firstArg as? Int32
            {
                latestValues.withLock { $0[address] = Int(value) }
            }
            else if let value = firstArg as? Int
            {
                latestValues.withLock { $0[address] = value }
            }

        case .string:
            if let value = firstArg as? String
            {
                latestValues.withLock { $0[address] = value }
            }

        case .bool:
            if let value = firstArg as? Bool
            {
                latestValues.withLock { $0[address] = value }
            }
            else if let value = firstArg as? Int32
            {
                latestValues.withLock { $0[address] = value != 0 }
            }
        }

        self.markDirty()
    }

    // MARK: - Address Binding Management

    fileprivate func addAddressBinding()
    {
        let newBinding = OSCAddressBinding(address: "/osc/\(addressBindings.count + 1)", dataType: .float)
        setSettings(OSCReceiveSettings(listenPort: listenPort, addressBindings: addressBindings + [newBinding]))
    }

    fileprivate func removeAddressBinding(id: UUID)
    {
        setSettings(OSCReceiveSettings(listenPort: listenPort, addressBindings: addressBindings.filter { $0.id != id }))
    }

    // MARK: - Port Management

    private func rebuildPorts()
    {
        let portNamesWeNeed = addressBindings.map { portNameForAddress($0.address) }
        let existingPortNames = self.outputPorts().map { $0.name }

        let portsNamesToRemove = Set(existingPortNames).subtracting(Set(portNamesWeNeed))

        // Remove ports that are no longer needed
        for portName in portsNamesToRemove
        {
            if let port = self.findPort(named: portName)
            {
                self.removePort(port)
            }
        }

        // Add or update ports
        for binding in addressBindings
        {
            let portName = portNameForAddress(binding.address)

            // Remove existing port if type changed
            if let existingPort = self.findPort(named: portName)
            {
                // Check if type matches, if not remove and recreate
                let typeMatches: Bool
                switch binding.dataType
                {
                case .float:
                    typeMatches = existingPort is NodePort<Float>
                case .int:
                    typeMatches = existingPort is NodePort<Int>
                case .string:
                    typeMatches = existingPort is NodePort<String>
                case .bool:
                    typeMatches = existingPort is NodePort<Bool>
                }

                if !typeMatches
                {
                    self.removePort(existingPort)
                }
                else
                {
                    continue // Port exists and type matches
                }
            }

            // Create new port
            let port: Port
            switch binding.dataType
            {
            case .float:
                port = NodePort<Float>(name: portName, kind: .Outlet, description: "OSC float value received at \(binding.address)")
            case .int:
                port = NodePort<Int>(name: portName, kind: .Outlet, description: "OSC integer value received at \(binding.address)")
            case .string:
                port = NodePort<String>(name: portName, kind: .Outlet, description: "OSC string value received at \(binding.address)")
            case .bool:
                port = NodePort<Bool>(name: portName, kind: .Outlet, description: "OSC boolean value received at \(binding.address)")
            }

            self.addDynamicPort(port)
            print("Added OSC port: \(portName)")
        }
    }

    private func portNameForAddress(_ address: String) -> String
    {
        // Clean up address to make valid port name
        // Remove leading slash and replace remaining slashes with underscores
        var name = address
        if name.hasPrefix("/")
        {
            name = String(name.dropFirst())
        }
        name = name.replacingOccurrences(of: "/", with: "_")
        return name
    }
}
