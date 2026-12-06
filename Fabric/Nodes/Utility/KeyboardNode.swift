//
//  KeyboardNode.swift
//  Fabric
//
//  Created by Anton Marini on 10/10/25.
//

#if os(macOS)

import SwiftUI
import Satin
import simd
import Metal

extension KeyEquivalent
{
    public var description: String
    {
        return String(self.character)
    }
}

extension EventModifiers : @retroactive Sequence
{

}

extension EventModifiers
{
    public var description: String
    {
        switch self
        {
        case .capsLock: return "􀆡 &"
        case .command: return "⌘ &"
        case .control: return "⌃ &"
        case .option: return "⌥ &"
        case .shift: return "⇧ &"
        default:
            return ""
        }
    }

    public var completeDescription: String
    {
        var string = ""
        for modifier in self
        {
            string += " " + modifier.description
        }

        return string
    }
}

// MARK: - Codable Key Binding

/// A Codable representation of a key binding since KeyPress is not Codable
public struct KeyBinding: Codable, Equatable, Sendable
{
    public let characters: String
    public let keyDescription: String
    public let modifiersDescription: String

    public init(from keyPress: KeyPress)
    {
        self.characters = keyPress.characters
        self.keyDescription = keyPress.key.description
        self.modifiersDescription = keyPress.modifiers.completeDescription
    }

    public init(characters: String, keyDescription: String, modifiersDescription: String)
    {
        self.characters = characters
        self.keyDescription = keyDescription
        self.modifiersDescription = modifiersDescription
    }
}

struct KeyboardKeyConfigView : View
{
    @FocusState private var focused: Bool

    @Bindable var model: KeyboardNode.SettingsModel
    let keypressIndex: Int

    var body: some View
    {
        let keyBinding: KeyBinding? = model.keyBindings[keypressIndex]

        HStack {
            Button("Bind key \(keypressIndex + 1)") {
                focused = true
            }
            .controlSize(.small)

            Text("\(keyBinding?.modifiersDescription ?? "Bind a key: ")  \(keyBinding?.keyDescription ?? "")")
                .focusable()
                .focused($focused)
                .onKeyPress(phases: .down) { press in
                    model.keyBindings[keypressIndex] = KeyBinding(from: press)
                    return .handled
                }
                .lineLimit(1)
                .font(.system(size: 10))
                .textFieldStyle(RoundedBorderTextFieldStyle())
        }
    }
}

struct KeyboardNodeView : View
{
    @Bindable var model: KeyboardNode.SettingsModel

    var body: some View
    {
        VStack(alignment: .leading)
        {
            Text("Configure Keyboard Output")
                .lineLimit(1)
                .font(.system(size: 10))

            ForEach(0 ..< model.keyBindings.count, id: \.self) { keyPressIdx in
                KeyboardKeyConfigView(model: model, keypressIndex: keyPressIdx)
            }

            Spacer()

            HStack
            {
                Spacer()

                Button("-") {
                    if model.keyBindings.isEmpty { return }
                    model.keyBindings.removeLast()
                }

                Spacer()

                Button("+") {
                    model.keyBindings.append(nil)
                }

                Spacer()
            }
        }
    }
}

/// The settings of a Keyboard node: its key bindings, one output each. A
/// slot not yet bound is nil.
public struct KeyboardSettings: NodeSettings
{
    public var keyBindings: [KeyBinding?]

    public init(keyBindings: [KeyBinding?])
    {
        self.keyBindings = keyBindings
    }
}

public class KeyboardNode : Node
{
    override public class var name: String { "Keyboard" }
    override public class var nodeType:Node.NodeType { Node.NodeType.Parameter(parameterType: .IO) }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Provider }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String { "Configure and detect keypresses" }

    // MARK: - Codable

    private enum KeyboardCodingKeys: String, CodingKey
    {
        case keyBindings
    }

    public required init(from decoder: any Decoder) throws
    {
        try super.init(from: decoder)

        let container = try decoder.container(keyedBy: KeyboardCodingKeys.self)
        let decodedBindings = try container.decodeIfPresent([KeyBinding?].self, forKey: .keyBindings)

        self.keyBindings = decodedBindings ?? [nil]
        self.rebuildPorts()
    }

    override public var settings: (any NodeSettings)? { KeyboardSettings(keyBindings: keyBindings) }

    override public func apply(_ settings: any NodeSettings)
    {
        guard let settings = settings as? KeyboardSettings else { return }
        if settings.keyBindings != keyBindings { keyBindings = settings.keyBindings }
        super.apply(settings)
    }

    public required init(context: Context)
    {
        super.init(context: context)
    }

    public convenience init(context: Context, keyBindings: [KeyBinding])
    {
        self.init(context: context, settings: KeyboardSettings(keyBindings: keyBindings.map { Optional($0) }))
    }

    public convenience init(context: Context, settings: KeyboardSettings)
    {
        self.init(context: context)
        self.apply(settings)
    }

    // MARK: - Execution

    override public func execute(renderer: GraphRenderer,
                                 executionInfo: GraphExecutionInfo,
                                 renderPassDescriptor: MTLRenderPassDescriptor,
                                 commandBuffer: MTLCommandBuffer)
    throws
    {
        if let eventInfo = executionInfo.eventInfo,
           let event = eventInfo.event,
           (event.type == .keyDown || event.type == .keyUp),
           let characters = event.characters
        {
            for keyBinding in keyBindings
            {
                if let keyBinding,
                   let portName = self.portNameForKeyBinding(keyBinding),
                   let port = self.findPort(named: portName) as? NodePort<Bool>
                {
                    if characters == keyBinding.characters
                    {
                        port.send(event.type == .keyDown)
                    }
                }
            }
        }
    }

    // MARK: - Properties

    fileprivate var keyBindings: [KeyBinding?] = [nil]
    {
        didSet
        {
            self.rebuildPorts()
            self.performOnMainAsync { [weak self] in self?._settingsModelStorage?.refreshFromNode() }
        }
    }

    // MARK: - Settings View

    override public func providesSettingsView() -> Bool { true }

    override public func settingsView() -> AnyView
    {
        AnyView(KeyboardNodeView(model: settingsModel))
    }

    // MARK: - Settings Model

    @MainActor
    @Observable final class SettingsModel
    {
        var keyBindings: [KeyBinding?]
        {
            didSet
            {
                guard keyBindings != node?.keyBindings else { return }
                node?.setSettings(KeyboardSettings(keyBindings: keyBindings))
            }
        }
        private weak var node: KeyboardNode?

        init(node: KeyboardNode)
        {
            self.node = node
            self.keyBindings = node.keyBindings
        }

        func refreshFromNode()
        {
            guard let node, keyBindings != node.keyBindings else { return }
            keyBindings = node.keyBindings
        }
    }

    private var settingsModel: SettingsModel
    {
        performOnMainSync
        {
            if let model = _settingsModelStorage { return model }
            let model = SettingsModel(node: self)
            _settingsModelStorage = model
            return model
        }
    }

    /// Nil until a settings view asks for it.
    private var _settingsModelStorage: SettingsModel?

    // MARK: - Internal

    private func rebuildPorts()
    {
        let portNamesWeNeed = self.keyBindings.compactMap { self.portNameForKeyBinding($0) }
        let existingPortNames = self.outputPorts().map { $0.name }

        let portNamesToRemove = Set(existingPortNames).subtracting(Set(portNamesWeNeed))
        let portNamesToAdd = Set(portNamesWeNeed).subtracting(portNamesToRemove)

        for portName in portNamesToRemove
        {
            if let port = self.findPort(named: portName) as? NodePort<Bool>
            {
                self.removePort(port)
            }
        }

        for portName in portNamesToAdd
        {
            if self.findPort(named: portName) == nil
            {
                let port = NodePort<Bool>(name: portName, kind: .Outlet,
                                         description: "True when key '\(portName)' is pressed")
                self.addDynamicPort(port)
            }
        }
    }

    private func portNameForKeyBinding(_ keyBinding: KeyBinding?) -> String?
    {
        guard let keyBinding else { return nil }
        return keyBinding.characters
    }
}

#endif // os(macOS)
