//
//  PointLoaderNode.swift
//  Fabric
//

import Foundation
import Metal
import Satin
import SwiftUI
import UniformTypeIdentifiers

/// Loads a point cloud (.ply, .pcd, .xyz, .pts) as Points: position, plus color, normal and
/// intensity when the file has them (`PointCloudPoints`), with bounds. Execution Policy
/// picks whether the file loads within the frame, or off the render thread (`BackgroundLoader`).
public final class PointLoaderNode: Node, NodeFileLoadingProtocol, NodeExecutionPolicy
{
    public static var supportedContentTypes: [UTType]
    {
        PointCloudFormat.allCases.compactMap { UTType(filenameExtension: $0.rawValue) }
    }

    override public class var name: String { "Point Loader" }
    override public class var nodeType: Node.NodeType { .Points }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Provider }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String
    {
        "Loads a point cloud (.ply, .pcd, .xyz, .pts) as Points with bounds. Draw them through Geometry Compose (primitive Point) with any material that has point sprites on. For Gaussian splats, use Gaussian Splat Loader."
    }

    override public class func registerPorts() -> [(name: String, port: Port)]
    {
        super.registerPorts() + [
            ("inputFilePath", ParameterPort(parameter: StringParameter("Point File", "", .filepicker, "The .ply, .pcd, .xyz or .pts file to load"))),
            ("inputOrientation", ParameterPort(parameter: StringParameter("Orientation", PointOrientation.asStored.rawValue,
                                                                          PointOrientation.allCases.map(\.rawValue), .dropdown,
                                                                          "Turns the cloud into Fabric's y-up: Z Up for scans and ROS/PCL clouds"))),
            ("inputCenterAndFit", ParameterPort(parameter: BoolParameter("Center & Fit", false, .toggle, "Centers the cloud on the origin and scales its largest side to 1 unit, as primitives are; off, it sits where the file puts it. Changing it loads the file again"))),
            ("outputPoints", NodePort<Satin.Points>(name: "Points", kind: .Outlet, description: "The points: position, plus color, normal and intensity when the file has them")),
            ("outputCount", NodePort<Int>(name: "Count", kind: .Outlet, description: "How many points were loaded")),
        ]
    }

    public var inputFilePath: ParameterPort<String> { port(named: "inputFilePath") }
    public var inputOrientation: ParameterPort<String> { port(named: "inputOrientation") }
    public var inputCenterAndFit: ParameterPort<Bool> { port(named: "inputCenterAndFit") }
    public var outputPoints: NodePort<Satin.Points> { port(named: "outputPoints") }
    public var outputCount: NodePort<Int> { port(named: "outputCount") }

    // MARK: - Settings

    private var policySettings: ExecutionPolicySettings
    {
        didSet
        {
            performOnMainAsync { [weak self] in self?.settingsModelStorage?.refreshFromNode() }
        }
    }

    public var executionPolicy: ExecutionPolicy
    {
        get { policySettings.executionPolicy }
        set { setSettings(ExecutionPolicySettings(executionPolicy: newValue)) }
    }

    public required init(context: Context)
    {
        policySettings = .defaults
        super.init(context: context)
    }

    public init(context: Context, settings: ExecutionPolicySettings)
    {
        policySettings = settings
        super.init(context: context)
    }

    public required init(from decoder: any Decoder) throws
    {
        policySettings = (try? ExecutionPolicySettings(from: decoder)) ?? .defaults
        try super.init(from: decoder)
    }

    override public var settings: (any NodeSettings)? { policySettings }

    override public func apply(_ settings: any NodeSettings)
    {
        guard let settings = settings as? ExecutionPolicySettings else { return }
        policySettings = settings
        super.apply(settings)
    }

    /// Nil until a settings view asks for it.
    private var settingsModelStorage: NodeSettingsModel<ExecutionPolicySettings>?

    private var settingsModel: NodeSettingsModel<ExecutionPolicySettings>
    {
        performOnMainSync
        {
            if let model = settingsModelStorage { return model }
            let model = NodeSettingsModel(node: self, settings: policySettings)
            settingsModelStorage = model
            return model
        }
    }

    override public func providesSettingsView() -> Bool { true }

    override public func settingsView() -> AnyView
    {
        performOnMainSync { AnyView(ExecutionPolicySettingsView(model: settingsModel, caption: "Synchronous loads the file before the frame goes on, so exports always have the points. Asynchronous keeps rendering and sends them in a later frame.")) }
    }

    override public var settingsSize: SettingsViewSize { .Small }

    // MARK: - File loading

    public convenience init(context: Context, fileURL: URL) throws
    {
        self.init(context: context)
        setFileURL(fileURL)
    }

    public func setFileURL(_ url: URL)
    {
        inputFilePath.value = url.fileReference(relativeTo: graph?.fileReferenceBaseURL)
    }

    /// Reads `url` and turns it into Fabric's frame: what a load runs.
    static func load(url: URL, orientation: PointOrientation, centerAndFit: Bool = false) throws -> PointCloud
    {
        var cloud = try SplatLoadError.opening(url) { try PointCloudReader.read(url: url) }
        cloud.reorient(orientation)
        if centerAndFit { cloud.centerAndFit() }
        return cloud
    }

    /// What a loaded cloud publishes: its Points (nil when it has none), its count, and a status.
    static func publishable(_ cloud: PointCloud, device: MTLDevice) throws -> Publishable
    {
        guard cloud.count > 0 else { return Publishable(points: nil, count: 0, status: .warning("The file has no points")) }
        return Publishable(points: try PointCloudPoints.publish(cloud, device: device), count: cloud.count, status: nil)
    }

    struct Publishable
    {
        let points: Satin.Points?
        let count: Int
        let status: NodeStatus?
    }

    private let loader = BackgroundLoader<Publishable>()
    /// A load was cut short when the node was disabled: run it again once it executes.
    private var reloadWhenEnabled = false
    /// Reported through `deriveStatuses()`; the editor refreshes on a change.
    private var loadStatus: NodeStatus?
    {
        didSet { if loadStatus != oldValue { invalidatePresentation() } }
    }

    override public func deriveStatuses() -> [NodeStatus]
    {
        loadStatus.map { [$0] } ?? []
    }

    // Provider nodes execute every pass, so a finished background load is picked up on the next one.
    override public func execute(renderer: GraphRenderer,
                                 executionInfo: GraphExecutionInfo,
                                 renderPassDescriptor: MTLRenderPassDescriptor,
                                 commandBuffer: MTLCommandBuffer) throws
    {
        if inputFilePath.valueDidChange
        {
            normalizeFileReference(inputFilePath)
        }

        // Synchronous never leaves a load running: one started Asynchronous is run again here.
        let mustFinishLoad = executionPolicy == .synchronous && loader.isLoading
        if inputFilePath.valueDidChange || inputOrientation.valueDidChange || inputCenterAndFit.valueDidChange || reloadWhenEnabled || mustFinishLoad
        {
            reloadWhenEnabled = false
            try startLoad()
        }

        guard let result = loader.takeFinished() else { return }
        switch result
        {
        case .success(let loaded):
            loadStatus = loaded.status
            outputPoints.send(loaded.points, force: true)
            outputCount.send(loaded.count)
        case .failure(let error):
            sendEmptyOutputs()
            throw FabricError(.execution(.failed), severity: .recoverable,
                              message: "Could not load points: \(error)", underlyingError: error)
        }
    }

    /// Loads what the inputs name, as Execution Policy says, withdrawing any earlier request.
    private func startLoad() throws
    {
        loader.cancel()

        guard let path = inputFilePath.value, !path.isEmpty else
        {
            sendEmptyOutputs()
            return
        }

        // Parsing the reference only; the load itself opens the file.
        guard let url = URL(fileReference: path, relativeTo: graph?.fileReferenceBaseURL) else
        {
            sendEmptyOutputs()
            throw FabricError(.execution(.fileNotFound), severity: .recoverable, message: "Point file path is invalid: \(path)")
        }

        let orientation = PointOrientation(rawValue: inputOrientation.value ?? "") ?? .asStored
        let centerAndFit = inputCenterAndFit.value ?? false
        let device = context.device
        loader.load(executionPolicy) {
            let cloud = try Self.load(url: url, orientation: orientation, centerAndFit: centerAndFit)
            try Task.checkCancellation()
            return try Self.publishable(cloud, device: device)
        }
    }

    private func sendEmptyOutputs()
    {
        loadStatus = nil
        outputPoints.send(nil, force: true)
        outputCount.send(0)
    }

    override public func disableExecution(renderer: GraphRenderer) throws
    {
        // A load in flight is withdrawn now and run again when the node next executes; a finished
        // one keeps its outputs.
        if loader.hasWork { reloadWhenEnabled = true }
        loader.cancel()
        try super.disableExecution(renderer: renderer)
    }
}
