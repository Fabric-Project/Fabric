//
//  SetPointAttributeNode.swift
//  Fabric
//

import Foundation
import Satin
import Metal
import SwiftUI
import simd

// MARK: - Node

/// Points with one attribute added or replaced by a stream, the rest as they were and nothing copied:
/// a color per point from Point Index and Stream Math, say.
public final class SetPointAttributeNode: Node
{
    override public class var name: String { "Set Point Attribute" }
    override public class var nodeType: Node.NodeType { .Points }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String { "Adds or replaces one attribute of points with a stream, without copying either: a color, size, normal or any other per point. Choose the attribute in Settings: a canonical one takes its own stream type, and a custom one a name and one to four components. The stream must have one element per point, as Point Index and Decompose Points give. With the stream unwired, the points pass through as they are." }

    private static let streamPortName = "inputStream"

    override public class func registerPorts(context: Context) -> [(name: String, port: Port)]
    {
        super.registerPorts(context: context) + [
            ("inputPoints", NodePort<Satin.Points>(name: "Points", kind: .Inlet, description: "The points to change")),
            ("outputPoints", NodePort<Satin.Points>(name: "Points", kind: .Outlet, description: "The points with the attribute set")),
        ]
    }

    public var inputPoints: NodePort<Satin.Points> { port(named: "inputPoints") }
    public var outputPoints: NodePort<Satin.Points> { port(named: "outputPoints") }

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

    /// Set by a settings change, so the next execute sets even unchanged inputs.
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

    /// The stream input as the settings type it, on the same id when only its type changes, between
    /// the points in and out.
    private func rebuildStreamPort()
    {
        let settings = attributeSettings
        addOrReplaceDynamicPortPreservingIdentity(name: Self.streamPortName, displayName: settings.displayName,
                                                  portType: .Stream(elementType: settings.streamElementType), kind: .Inlet,
                                                  description: "One \(settings.displayName.lowercased()) per point")
        let order = ["inputPoints", Self.streamPortName, "outputPoints"]
        let ordered: [Port] = order.compactMap { name in let port: Port? = findPort(named: name); return port }
        if ordered.count == ports.count { reorderPorts(ordered) }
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
        let streamPort: Port? = findPort(named: Self.streamPortName)
        guard settingsChanged || inputPoints.valueDidChange || streamPort?.valueDidChange == true else { return }
        settingsChanged = false

        guard let points = inputPoints.value else
        {
            setExecutionStatus(nil)
            outputPoints.send(nil)
            return
        }
        guard let stream = (streamPort as? any GPUStreamPort)?.currentStream else
        {
            setExecutionStatus(nil)
            outputPoints.send(points)
            return
        }

        // One element per point: the points' count, or the same GPU count they carry.
        let pointsCount: GPUStreamCount = points.drawArguments.map { .gpu($0, capacity: points.count) } ?? .known(points.count)
        guard stream.count == pointsCount else
        {
            setExecutionStatus(.warning("\(attributeSettings.displayName) needs one element per point, counted as the points are; the points pass through unchanged"))
            outputPoints.send(points)
            return
        }

        let name = attributeSettings.name
        var attributes = points.attributes.map { ($0.key, $0.attribute) }
        if let index = attributes.firstIndex(where: { $0.0 == name })
        {
            attributes[index].1 = stream.attribute
        }
        else
        {
            attributes.append((name, stream.attribute))
        }

        do
        {
            let changed = try Satin.Points(attributes: attributes, topology: points.topology,
                                           bounds: name == .position ? .unknown : points.bounds,
                                           drawArguments: points.drawArguments)
            setExecutionStatus(nil)
            outputPoints.send(changed)
        }
        catch
        {
            setExecutionStatus(.error("\(attributeSettings.displayName) can't be set on these points: \(error)"))
            outputPoints.send(nil)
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

        private weak var node: SetPointAttributeNode?

        init(node: SetPointAttributeNode)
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
        performOnMainSync { AnyView(SetPointAttributeSettingsView(model: settingsModel)) }
    }

    override public var settingsSize: SettingsViewSize { .Small }
}

struct SetPointAttributeSettingsView: View
{
    @Bindable var model: SetPointAttributeNode.SettingsModel

    var body: some View
    {
        PointAttributeSettingsForm(settings: $model.settings,
                                   caption: "The attribute the stream sets. A canonical one takes its own stream type; a custom one, a name and its components.")
    }
}
