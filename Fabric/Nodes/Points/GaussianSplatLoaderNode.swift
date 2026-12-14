//
//  GaussianSplatLoaderNode.swift
//  Fabric
//

import Foundation
import Metal
import Satin
import SwiftUI
import simd
import UniformTypeIdentifiers

/// Loads a Gaussian splat scene (.ply, .splat, .spz, .sog) and outputs it as one Points: position, color
/// with opacity, scale, rotation and, when the scene has them, its spherical harmonics (`sh`), all
/// by name (`SplatPoints`). Execution Policy picks whether the file loads within the frame, or off
/// the render thread (`BackgroundLoader`).
///
/// A 4D scene (.trigsbin, .splat4d) plays over time instead: Time picks the moment, Time Mode what
/// happens past its end. Its segments (clips, GOPs) stream from disk by offset, within Cache Size,
/// and the one showing is turned into Points on the GPU each time Time changes; its SH stays the
/// same buffer for the whole segment. Synchronous waits for the segment showing at Time;
/// Asynchronous holds the last frame until it's in memory.
public final class GaussianSplatLoaderNode: Node, NodeFileLoadingProtocol, NodeExecutionPolicy
{
    public static var supportedContentTypes: [UTType]
    {
        (SplatFileFormat.allCases.map(\.rawValue) + [Self.trigsbinExtension, Self.splat4dExtension]).compactMap { UTType(filenameExtension: $0) }
    }

    override public class var name: String { "Gaussian Splat Loader" }
    override public class var nodeType: Node.NodeType { .Points }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Provider }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String
    {
        "Loads a Gaussian splat scene (.ply, .splat, .spz or .sog) as one Points, with scale, rotation and spherical harmonics, for the Gaussian Splat Material. A 4D scene (.trigsbin or .splat4d) plays at Time, streaming from disk."
    }

    static let trigsbinExtension = "trigsbin"
    static let splat4dExtension = "splat4d"

    override public class func registerPorts() -> [(name: String, port: Port)]
    {
        super.registerPorts() + [
            ("inputFilePath", ParameterPort(parameter: StringParameter("Splat File", "", .filepicker, "The .ply, .splat, .spz, .sog, .trigsbin or .splat4d file to load"))),
            ("inputOrientation", ParameterPort(parameter: StringParameter("Orientation", SplatOrientation.automatic.rawValue,
                                                                          SplatOrientation.allCases.map(\.rawValue), .dropdown,
                                                                          "Auto turns COLMAP-frame .ply, .splat and .sog files y-up; .spz is already y-up"))),
            ("inputCenterAndFit", ParameterPort(parameter: BoolParameter("Center & Fit", false, .toggle, "Centers the splats on the origin and scales their largest side to 1 unit, as primitives are, going by all but the outermost 1% so strays don't count; a 4D scene is fitted by its first moment. Off, they sit where the file puts them. Changing it loads the file again"))),
            ("inputMinOpacity", ParameterPort(parameter: FloatParameter("Min Opacity", 0, 0, 0.2, .slider, "Drops splats fainter than this when loading a still scene; a 4D scene's opacity changes over time, so it keeps every splat"))),
            ("inputMaxSHDegree", ParameterPort(parameter: IntParameter("Max SH Degree", 3, 0, 3, .slider, "Keeps spherical harmonics up to this degree; lower saves memory"))),
            ("inputTime", ParameterPort(parameter: FloatParameter("Time", 0, .inputfield, "For a 4D scene: the moment to show, in seconds from its start. Wire a clock to play"))),
            ("inputTimeMode", ParameterPort(parameter: StringParameter("Time Mode", SplatTimeMode.loop.rawValue,
                                                                       SplatTimeMode.allCases.map(\.rawValue), .dropdown,
                                                                       "For a 4D scene: what Time past the end shows"))),
            ("inputCacheSize", ParameterPort(parameter: IntParameter("Cache Size", 4096, 256, 65536, .inputfield, "For a 4D scene: how many megabytes of clips to keep in memory"))),
            ("outputPoints", NodePort<Satin.Points>(name: "Points", kind: .Outlet, description: "The splats as Points")),
            ("outputCount", NodePort<Int>(name: "Count", kind: .Outlet, description: "How many splats were loaded")),
            ("outputAntialiased", NodePort<Bool>(name: "Antialiased", kind: .Outlet, description: "The scene was trained with a 2D antialiasing filter; turn on the material's Antialiased")),
            ("outputDuration", NodePort<Float>(name: "Duration", kind: .Outlet, description: "A 4D scene's length in seconds; 0 for a still one")),
            ("outputFrameRate", NodePort<Float>(name: "Frame Rate", kind: .Outlet, description: "A 4D scene's frames per second; 0 for a still one")),
            ("outputFrameCount", NodePort<Int>(name: "Frame Count", kind: .Outlet, description: "A 4D scene's frames; 0 for a still one")),
        ]
    }

    public var inputFilePath: ParameterPort<String> { port(named: "inputFilePath") }
    public var inputOrientation: ParameterPort<String> { port(named: "inputOrientation") }
    public var inputMinOpacity: ParameterPort<Float> { port(named: "inputMinOpacity") }
    public var inputMaxSHDegree: ParameterPort<Int> { port(named: "inputMaxSHDegree") }
    public var inputCenterAndFit: ParameterPort<Bool> { port(named: "inputCenterAndFit") }
    public var outputPoints: NodePort<Satin.Points> { port(named: "outputPoints") }
    public var outputCount: NodePort<Int> { port(named: "outputCount") }
    public var outputAntialiased: NodePort<Bool> { port(named: "outputAntialiased") }
    public var inputTime: ParameterPort<Float> { port(named: "inputTime") }
    public var inputTimeMode: ParameterPort<String> { port(named: "inputTimeMode") }
    public var inputCacheSize: ParameterPort<Int> { port(named: "inputCacheSize") }
    public var outputDuration: NodePort<Float> { port(named: "outputDuration") }
    public var outputFrameRate: NodePort<Float> { port(named: "outputFrameRate") }
    public var outputFrameCount: NodePort<Int> { port(named: "outputFrameCount") }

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
        performOnMainSync { AnyView(ExecutionPolicySettingsView(model: settingsModel, caption: "Synchronous loads the file, and a 4D scene's clip at Time, before the frame goes on, so exports never miss one. Asynchronous keeps rendering and sends them in a later frame.")) }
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

    private struct Loaded
    {
        let points: Satin.Points?
        let scene: SplatSummary
        /// A 4D scene, played at Time.
        let player: (any SplatTimelinePlayer)?
    }

    /// The parts of a scene the outputs report, kept after its arrays are released.
    private struct SplatSummary
    {
        let count: Int
        let antialiased: Bool
    }

    private let loader = BackgroundLoader<Loaded>()
    /// A load was cut short when the node was disabled: run it again once it executes.
    private var reloadWhenEnabled = false

    /// The 4D scene playing, if one is loaded.
    private var player: (any SplatTimelinePlayer)?
    /// The time and segment last published, so an unchanged Time sends nothing new.
    private var publishedTime: Double?
    private var publishedSegment: AnyObject?
    private var publishedSegmentIndex: Int?
    private var lastRequestedTime: Double?
    /// A 4D scene's Duration, Frame Rate, Frame Count and Antialiased wait for its first frame, so
    /// they never describe the previous scene's Points.
    private var timelineMetadataPending = false
    private var pendingAntialiased = false
    /// Min Opacity is set while a 4D scene plays, which it doesn't filter: shown as a warning.
    private var minOpacityIgnored = false

    override public func deriveStatuses() -> [NodeStatus]
    {
        minOpacityIgnored ? [.warning("Min Opacity filters still scenes only: a 4D scene's opacity changes over time, so every splat is kept")] : []
    }

    // Provider nodes execute every pass, so a finished background load is picked up on the next one: nothing
    // needs marking dirty from the load task.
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
        if inputFilePath.valueDidChange || inputOrientation.valueDidChange || inputCenterAndFit.valueDidChange
            || inputMinOpacity.valueDidChange || inputMaxSHDegree.valueDidChange || reloadWhenEnabled || mustFinishLoad
        {
            reloadWhenEnabled = false
            try startLoad()
        }

        try publishFinishedLoad()

        let ignoresMinOpacity = player != nil && (inputMinOpacity.value ?? 0) > 0
        if ignoresMinOpacity != minOpacityIgnored
        {
            minOpacityIgnored = ignoresMinOpacity
            invalidatePresentation()
        }

        if inputCacheSize.valueDidChange { player?.setBudget(cacheBudget) }
        if let player { try play(player, commandBuffer: commandBuffer) }
    }

    private var cacheBudget: Int { max(inputCacheSize.value ?? 4096, 64) << 20 }

    /// Shows `player` at Time: turns the segment showing then into Points when Time or the segment
    /// changed, and prefetches the next segment in the direction Time moves. While a
    /// segment loads, Asynchronous holds the last frame and Synchronous waits.
    private func play(_ player: any SplatTimelinePlayer, commandBuffer: MTLCommandBuffer) throws
    {
        let mode = SplatTimeMode(rawValue: inputTimeMode.value ?? "") ?? .loop
        let time = mode.resolve(Double(inputTime.value ?? 0), duration: player.duration, frameRate: player.frameRate)
        let index = player.segmentIndex(at: time)

        if let last = lastRequestedTime, last != time
        {
            let next = index + (time > last ? 1 : -1)
            if next >= 0 && next < player.segmentCount { player.prefetch(next) }
        }
        lastRequestedTime = time

        guard time != publishedTime || publishedSegmentIndex != index else { return }
        guard let frame = try player.frame(at: time, policy: executionPolicy, commandBuffer: commandBuffer, allocator: context.gpuAllocator) else { return }

        outputPoints.send(frame.points, force: true)
        if frame.segment !== publishedSegment
        {
            outputCount.send(frame.count)
        }
        if timelineMetadataPending
        {
            timelineMetadataPending = false
            outputDuration.send(Float(player.duration))
            outputFrameRate.send(Float(player.frameRate))
            outputFrameCount.send(player.frameCount)
            outputAntialiased.send(pendingAntialiased)
        }
        publishedTime = time
        publishedSegment = frame.segment
        publishedSegmentIndex = index
    }

    /// Loads what the inputs name, as Execution Policy says. The previous request is withdrawn
    /// first, whether or not this one turns out valid.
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
            throw FabricError(.execution(.fileNotFound), severity: .recoverable, message: "Splat file path is invalid: \(path)")
        }

        let orientation = SplatOrientation(rawValue: inputOrientation.value ?? "") ?? .automatic
        let minOpacity = inputMinOpacity.value ?? 0
        let maxDegree = inputMaxSHDegree.value ?? 3
        let centerAndFit = inputCenterAndFit.value ?? false
        let device = context.device
        let budget = cacheBudget

        let policy = executionPolicy
        loader.load(policy) {
            switch url.pathExtension.lowercased()
            {
            case Self.trigsbinExtension:
                let file = try SplatLoadError.opening(url) { try TrigsbinFile(url: url) }
                let player = try TrigsTimelinePlayer(file: file, device: device, orientation: orientation,
                                                     maxSHDegree: maxDegree, centerAndFit: centerAndFit, budget: budget)
                // Start on the first clip, so it's ready when Time first asks. Synchronous loads
                // the clip at Time itself.
                if policy == .asynchronous { player.prefetch(0) }
                return Loaded(points: nil, scene: SplatSummary(count: file.clips.first?.count ?? 0, antialiased: false),
                              player: player)

            case Self.splat4dExtension:
                let file = try SplatLoadError.opening(url) { try Splat4DFile(url: url) }
                let player = try Splat4DTimelinePlayer(file: file, device: device, orientation: orientation,
                                                       centerAndFit: centerAndFit, budget: budget)
                if policy == .asynchronous { player.prefetch(0) }
                return Loaded(points: nil, scene: SplatSummary(count: file.count, antialiased: false), player: player)

            default:
                var scene = try SplatLoadError.opening(url) { try SplatReader.read(url: url, orientation: orientation) }
                try Task.checkCancellation()
                scene.prune(minimumOpacity: minOpacity)
                scene.limitSHDegree(to: maxDegree)
                if centerAndFit { scene.centerAndFit() }
                try Task.checkCancellation()
                let points = try SplatPoints.publish(scene, device: device)
                return Loaded(points: points,
                              scene: SplatSummary(count: scene.count, antialiased: scene.antialiased),
                              player: nil)
            }
        }
    }

    private func publishFinishedLoad() throws
    {
        guard let result = loader.takeFinished() else { return }

        switch result
        {
        case .success(let loaded):
            player = loaded.player
            publishedTime = nil
            publishedSegment = nil
            publishedSegmentIndex = nil
            lastRequestedTime = nil
            if loaded.player != nil
            {
                // Points follow once the first clip is in memory, and the rest with them.
                timelineMetadataPending = true
                pendingAntialiased = loaded.scene.antialiased
            }
            else
            {
                timelineMetadataPending = false
                outputPoints.send(loaded.points, force: true)
                outputCount.send(loaded.scene.count)
                outputDuration.send(0)
                outputFrameRate.send(0)
                outputFrameCount.send(0)
                outputAntialiased.send(loaded.scene.antialiased)
            }
        case .failure(let error):
            sendEmptyOutputs()
            throw FabricError(.execution(.failed), severity: .recoverable,
                              message: "Could not load splats: \(error)", underlyingError: error)
        }
    }

    /// Every output at once, so Count and Antialiased never describe splats that are gone.
    private func sendEmptyOutputs()
    {
        player = nil
        publishedTime = nil
        publishedSegment = nil
        publishedSegmentIndex = nil
        lastRequestedTime = nil
        timelineMetadataPending = false
        outputDuration.send(0)
        outputFrameRate.send(0)
        outputFrameCount.send(0)
        outputPoints.send(nil, force: true)
        outputCount.send(0)
        outputAntialiased.send(false)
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

/// What a 4D scene shows for Time past its end.
public enum SplatTimeMode: String, CaseIterable, Sendable
{
    case loop = "Loop"
    case clamp = "Clamp"
    case pingPong = "Ping-Pong"

    /// `time` within `[0, duration)`: wrapped, held at the ends, or bounced back and forth.
    func resolve(_ time: Double, duration: Double, frameRate: Double) -> Double
    {
        guard duration > 0, time.isFinite else { return 0 }
        let last = max(duration - 1 / max(frameRate, 1), 0)
        switch self
        {
        case .loop:
            let wrapped = time.truncatingRemainder(dividingBy: duration)
            return wrapped < 0 ? wrapped + duration : wrapped
        case .clamp:
            return min(max(time, 0), last)
        case .pingPong:
            let period = 2 * duration
            var phase = time.truncatingRemainder(dividingBy: period)
            if phase < 0 { phase += period }
            return min(phase < duration ? phase : period - phase, last)
        }
    }
}

enum SplatLoadError: Error, CustomStringConvertible
{
    case notFound(URL)

    var description: String
    {
        switch self
        {
        case .notFound(let url): return "File not found: \(url.path)"
        }
    }

    /// Runs `open`, reporting a missing file as `notFound`.
    static func opening<T>(_ url: URL, _ open: () throws -> T) throws -> T
    {
        do { return try open() }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile
        {
            throw SplatLoadError.notFound(url)
        }
    }
}
