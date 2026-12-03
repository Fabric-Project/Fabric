//
//  GetPointAttributeNode.swift
//  Fabric
//

import Foundation
import Satin
import Metal
import SwiftUI
import simd

/// One attribute of Points as a stream, without copying: the attribute's own buffer. The inverse of
/// Points Set Attribute. Points a GPU pass counted give a stream that carries that count.
public final class GetPointAttributeNode: Node
{
    override public class var name: String { "Points Get Attribute" }
    override public class var nodeType: Node.NodeType { .Streams }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String { "One attribute of points as a stream, without copying it: a color, size, normal or any other per point. Choose the attribute in Settings: a canonical one gives its own stream type, and a custom one a name and one to four components. Outputs nothing when the points don't carry it. Inverse of Points Set Attribute; Points Decompose gives several at once." }

    private static let streamPortName = "outputStream"

    override public class func registerPorts(context: Context) -> [(name: String, port: Port)]
    {
        super.registerPorts(context: context) + [
            ("inputPoints", NodePort<Satin.Points>(name: "Points", kind: .Inlet, description: "The points to read")),
        ]
    }

    public var inputPoints: NodePort<Satin.Points> { port(named: "inputPoints") }

    // MARK: Settings

    private(set) var attributeSettings: PointAttributeSettings
    {
        didSet
        {
            rebuildStreamPort()
            settingsChanged = true
            invalidatePresentation()
            performOnMainAsync { [weak self] in self?._settingsModelStorage?.refreshFromNode() }
        }
    }

    /// Set by a settings change, so the next execute reads even unchanged points.
    private var settingsChanged = true
    private var executionStatus: NodeStatus?

    public required init(context: Context)
    {
        self.attributeSettings = .standard
        super.init(context: context)
        rebuildStreamPort()
    }

    public init(context: Context, settings: PointAttributeSettings)
    {
        self.attributeSettings = settings.normalized()
        super.init(context: context)
        rebuildStreamPort()
    }

    public required init(from decoder: any Decoder) throws
    {
        self.attributeSettings = ((try? PointAttributeSettings(from: decoder)) ?? .standard).normalized()
        try super.init(from: decoder)
        rebuildStreamPort()
    }

    override public var settings: (any NodeSettings)? { attributeSettings }

    override public func apply(_ settings: any NodeSettings)
    {
        guard let settings = settings as? PointAttributeSettings else { return }
        attributeSettings = settings.normalized()
        super.apply(settings)
    }

    /// The stream output as the settings type it, on the same id when only its type changes.
    private func rebuildStreamPort()
    {
        let settings = attributeSettings
        addOrReplaceDynamicPortPreservingIdentity(name: Self.streamPortName, displayName: settings.displayName,
                                                  portType: .Stream(elementType: settings.streamElementType), kind: .Outlet,
                                                  description: "One \(settings.displayName.lowercased()) per point")
    }

    override public func deriveSubtitle() -> String? { attributeSettings.displayName }

    // MARK: Status

    override public func deriveStatuses() -> [NodeStatus]
    {
        executionStatus.map { [$0] } ?? []
    }

    private func setExecutionStatus(_ status: NodeStatus?)
    {
        guard status != executionStatus else { return }
        executionStatus = status
        invalidatePresentation()
    }

    // MARK: Execute

    override public func execute(renderer: GraphRenderer,
                                 executionInfo: GraphExecutionInfo,
                                 renderPassDescriptor: MTLRenderPassDescriptor,
                                 commandBuffer: MTLCommandBuffer) throws
    {
        guard settingsChanged || inputPoints.valueDidChange else { return }
        settingsChanged = false

        let streamPort: Port? = findPort(named: Self.streamPortName)
        guard let output = streamPort as? any GPUStreamPort else { return }

        guard let points = inputPoints.value else
        {
            setExecutionStatus(nil)
            output.clearStream()
            return
        }
        let displayName = attributeSettings.displayName
        guard let attribute = points.attribute(attributeSettings.name) else
        {
            setExecutionStatus(.warning("These points have no \(displayName.lowercased())"))
            output.clearStream()
            return
        }

        // A GPU pass's count travels with the stream, so downstream reads stop where it says.
        let count: GPUStreamCount = points.drawArguments.map { .gpu($0, capacity: points.count) } ?? .known(points.count)
        do
        {
            try output.sendStream(attribute: attribute, count: count)
            setExecutionStatus(nil)
        }
        catch
        {
            setExecutionStatus(.warning("These points' \(displayName.lowercased()) can't be read as the type set here"))
            output.clearStream()
        }
    }

    // MARK: Settings View

    @MainActor
    @Observable final class SettingsModel
    {
        var settings: PointAttributeSettings
        {
            didSet
            {
                guard let node, settings != node.attributeSettings else { return }
                node.setSettings(settings)
            }
        }

        private weak var node: GetPointAttributeNode?

        init(node: GetPointAttributeNode)
        {
            self.node = node
            self.settings = node.attributeSettings
        }

        func refreshFromNode()
        {
            guard let node, settings != node.attributeSettings else { return }
            settings = node.attributeSettings
        }
    }

    /// Nil until a settings view asks for it.
    private var _settingsModelStorage: SettingsModel?

    var settingsModel: SettingsModel
    {
        performOnMainSync
        {
            if let model = _settingsModelStorage { return model }
            let model = SettingsModel(node: self)
            _settingsModelStorage = model
            return model
        }
    }

    override public func providesSettingsView() -> Bool { true }

    override public func settingsView() -> AnyView
    {
        performOnMainSync { AnyView(GetPointAttributeSettingsView(model: settingsModel)) }
    }

    override public var settingsSize: SettingsViewSize { .Small }
}

struct GetPointAttributeSettingsView: View
{
    @Bindable var model: GetPointAttributeNode.SettingsModel

    var body: some View
    {
        PointAttributeSettingsForm(settings: $model.settings,
                                   caption: "The attribute to read. A canonical one gives its own stream type; a custom one, a name and its components.")
    }
}
