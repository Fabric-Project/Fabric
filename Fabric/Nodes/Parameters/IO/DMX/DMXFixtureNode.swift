//
//  DMXFixtureNode.swift
//  Fabric
//
//  Builds one fixture's DMX channels from named controls (dimmer, colour,
//  pan, tilt, …) in the order its manual lists them, with 16-bit coarse +
//  fine pairs where the fixture has them (pan16 / tilt16 for smooth moving
//  heads). Feed Channels into DMX Output at the fixture's start address.
//

import Foundation
import Satin
import simd
import Metal

public class DMXFixtureNode: Node
{
    override public class var name: String { "DMX Fixture" }
    override public class var nodeType: Node.NodeType { .Parameter(parameterType: .IO) }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String {
        "Builds one light's DMX channels from named controls, in the order its manual lists them. Layout is a list like 'pan16, tilt16, dimmer, red, green, blue, white, strobe': each name reads the matching input (0–1), '16' makes a coarse + fine pair for smooth movement, 'fixed:255' sends a constant, and 'skip' leaves a channel at 0. Wire Channels into DMX Output with Start Channel at the fixture's address; for several fixtures, join their Channels with Array Append."
    }

    /// Layout names and the inputs they read. Red, green and blue read Color.
    static let controls: [(name: String, key: String, label: String, initialValue: Float, help: String)] = [
        ("dimmer", "inputDimmer", "Dimmer", 1.0, "Overall brightness"),
        ("white", "inputWhite", "White", 0.0, "White LED"),
        ("amber", "inputAmber", "Amber", 0.0, "Amber LED"),
        ("uv", "inputUV", "UV", 0.0, "UV LED"),
        ("pan", "inputPan", "Pan", 0.5, "Horizontal position (0.5 = centre)"),
        ("tilt", "inputTilt", "Tilt", 0.5, "Vertical position (0.5 = centre)"),
        ("speed", "inputSpeed", "Speed", 0.0, "Pan / tilt speed channel (often 0 = fastest; see the manual)"),
        ("strobe", "inputStrobe", "Strobe", 0.0, "Strobe / shutter channel (many fixtures need a value to open the shutter)"),
        ("zoom", "inputZoom", "Zoom", 0.0, "Beam angle"),
        ("focus", "inputFocus", "Focus", 0.0, "Beam focus"),
        ("gobo", "inputGobo", "Gobo", 0.0, "Gobo wheel"),
        ("colorwheel", "inputColorWheel", "Color Wheel", 0.0, "Colour wheel (fixtures without RGB LEDs)"),
        ("extra1", "inputExtra1", "Extra 1", 0.0, "Any other channel, as 'extra1' in Layout"),
        ("extra2", "inputExtra2", "Extra 2", 0.0, "Any other channel, as 'extra2' in Layout"),
        ("extra3", "inputExtra3", "Extra 3", 0.0, "Any other channel, as 'extra3' in Layout"),
        ("extra4", "inputExtra4", "Extra 4", 0.0, "Any other channel, as 'extra4' in Layout"),
    ]

    static let controlNames = Set(DMXFixtureNode.controls.map(\.name))

    override public class func registerPorts() -> [(name: String, port: Port)]
    {
        let layout: [(name: String, port: Port)] =
        [
            ("inputLayout", ParameterPort(parameter: StringParameter("Layout", "pan16, tilt16, dimmer, red, green, blue, white, strobe", .inputfield, "The fixture's channels in order, from its manual's DMX chart: dimmer, red, green, blue, white, amber, uv, pan, tilt, speed, strobe, zoom, focus, gobo, colorwheel, extra1–4. Add 16 for a coarse + fine pair (pan16); fixed:N for a constant 0–255; skip for an unused channel"))),
            ("inputColor", ParameterPort(parameter: Float4Parameter("Color", simd_float4(1, 1, 1, 1), .zero, .one, .colorpicker, "Colour for the red, green and blue channels"))),
        ]
        let controls: [(name: String, port: Port)] = Self.controls.map { control -> (name: String, port: Port) in
            let slider: Port = ParameterPort(parameter: FloatParameter(control.label, control.initialValue, 0.0, 1.0, .slider, control.help))
            return (name: control.key, port: slider)
        }
        let outputs: [(name: String, port: Port)] =
        [
            ("outputChannels", NodePort<ContiguousArray<Float>>(name: "Channels", kind: .Outlet, description: "This fixture's channels, 0–1, in Layout order: DMX Output's Channels")),
            ("outputChannelCount", NodePort<Int>(name: "Channel Count", kind: .Outlet, description: "Channels the fixture uses: the next fixture's address is this one's plus Channel Count")),
            ("outputStatus", NodePort<String>(name: "Status", kind: .Outlet, description: "The channel map, e.g. 1-2 pan, 3-4 tilt, 5 dimmer")),
        ]
        return super.registerPorts() + layout + controls + outputs
    }

    public var inputLayout: ParameterPort<String>                { port(named: "inputLayout") }
    public var inputColor: ParameterPort<simd_float4>            { port(named: "inputColor") }
    public var outputChannels: NodePort<ContiguousArray<Float>>  { port(named: "outputChannels") }
    public var outputChannelCount: NodePort<Int>                 { port(named: "outputChannelCount") }
    public var outputStatus: NodePort<String>                    { port(named: "outputStatus") }

    // MARK: - State

    private var layout: DMXFixtureLayout? = nil
    private var channels = ContiguousArray<Float>()   // reused frame to frame
    private var problem: NodeStatus? = nil
    {
        didSet { if problem != oldValue { invalidatePresentation() } }
    }

    override public func deriveStatuses() -> [NodeStatus] { problem.map { [$0] } ?? [] }

    override public func execute(renderer: GraphRenderer,
                                 executionInfo: GraphExecutionInfo,
                                 renderPassDescriptor: MTLRenderPassDescriptor,
                                 commandBuffer: MTLCommandBuffer)
    throws
    {
        let anyInputChanged = self.ports.contains { $0.kind == .Inlet && $0.valueDidChange }
        guard anyInputChanged else { return }

        // Parse the layout only when its text changes.
        if self.layout == nil || self.inputLayout.valueDidChange
        {
            let parsedLayout = DMXFixtureLayout(text: self.inputLayout.value ?? "", knownControlNames: Self.controlNames)
            self.layout = parsedLayout
            self.problem = parsedLayout.unknownEntries.isEmpty
                ? nil
                : .warning("Not understood: \(parsedLayout.unknownEntries.joined(separator: ", ")). Known: red, green, blue, \(Self.controls.map(\.name).joined(separator: ", ")), fixed:N, skip")
            self.outputStatus.send(parsedLayout.channelMap)
            self.outputChannelCount.send(parsedLayout.channelCount)
        }
        guard let layout = self.layout else { return }

        let color = self.inputColor.value ?? simd_float4(1, 1, 1, 1)
        layout.write(into: &self.channels) { name in
            switch name
            {
            case "red": return color.x
            case "green": return color.y
            case "blue": return color.z
            default:
                guard let control = Self.controls.first(where: { $0.name == name }) else { return 0 }
                return self.port(named: control.key, as: ParameterPort<Float>.self).value ?? control.initialValue
            }
        }
        self.outputChannels.send(self.channels)
    }
}
