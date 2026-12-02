import Foundation
import Metal
import Satin
import SwiftUI

public struct ParticleTrailSettings: NodeSettings {
    public enum MissingParticles: String, Codable, CaseIterable, Sendable {
        case fadeOut = "Fade Out"
        case remove = "Remove"
    }
    public var idAttribute: String
    public var maximumSamples: Int
    public var maximumParticles: Int
    public var missingParticles: MissingParticles

    public init(idAttribute: String, maximumSamples: Int, maximumParticles: Int, missingParticles: MissingParticles) {
        self.idAttribute = idAttribute
        self.maximumSamples = maximumSamples
        self.maximumParticles = maximumParticles
        self.missingParticles = missingParticles
    }
    public static let standard = ParticleTrailSettings(idAttribute: "ID", maximumSamples: 128, maximumParticles: 256, missingParticles: .fadeOut)

    func normalized() -> Self {
        var result = self
        result.idAttribute = idAttribute.trimmingCharacters(in: .whitespacesAndNewlines)
        if result.idAttribute.isEmpty || ["Trail Age", "Trail Progress"].contains(result.idAttribute) { result.idAttribute = "ID" }
        result.maximumSamples = min(max(maximumSamples, 2), 1024)
        result.maximumParticles = min(max(maximumParticles, 1), 4096)
        return result
    }
}

/// Records bounded particle histories on the GPU, matched by stable identity rather than index.
public final class ParticleTrailNode: Node {
    override public class var name: String { "Particle Trail" }
    override public class var nodeType: Node.NodeType { .Points }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .TimeBase }
    override public class var nodeDescription: String {
        "Records one open trail per stable particle ID on the GPU. Captures Color and Size, and adds Trail Age (seconds) and Trail Progress (0 to 1). New particles beyond Maximum Particles are dropped. Use the GPU tessellator in Points to Line Geometry."
    }
    override public class func registerPorts(context: Context) -> [(name: String, port: Port)] {
        super.registerPorts(context: context) + [
            ("inputPoints", NodePort<Satin.Points>(name: "Points", kind: .Inlet, description: "Particles with a stable nonnegative integral ID attribute; duplicates use the first input, invalid IDs are ignored")),
            ("inputRecord", ParameterPort(parameter: BoolParameter("Record", true, .toggle, "Append samples; existing samples still expire when off"))),
            ("inputLifetime", ParameterPort(parameter: FloatParameter("Lifetime", 2, .inputfield, "Seconds before a recorded sample expires"))),
            ("inputMinimumDistance", ParameterPort(parameter: FloatParameter("Minimum Distance", 0, .inputfield, "Minimum distance from the previous recorded sample"))),
            ("inputReset", ParameterPort(parameter: BoolParameter("Reset", false, .toggle, "Clear history on the rising edge; recording begins again from the current particles"))),
            ("outputPoints", NodePort<Satin.Points>(name: "Points", kind: .Outlet, description: "GPU-counted points and open strips, oldest to newest in each trail")),
        ]
    }
    public var inputPoints: NodePort<Satin.Points> { port(named: "inputPoints") }
    public var inputRecord: ParameterPort<Bool> { port(named: "inputRecord") }
    public var inputLifetime: ParameterPort<Float> { port(named: "inputLifetime") }
    public var inputMinimumDistance: ParameterPort<Float> { port(named: "inputMinimumDistance") }
    public var inputReset: ParameterPort<Bool> { port(named: "inputReset") }
    public var outputPoints: NodePort<Satin.Points> { port(named: "outputPoints") }
    private(set) var trailSettings: ParticleTrailSettings
    private let kernel = ComputeKernel()
    private let history = ParticleTrailHistory()
    private var changed = true
    private var latestPossibleSampleTime: TimeInterval?
    private var lastTime: TimeInterval?
    private var timeOrigin: TimeInterval?
    private var resetWasHigh = false
    private var failure: String? { didSet { if failure != oldValue { invalidatePresentation() } } }

    public required init(context: Context) {
        trailSettings = .standard
        super.init(context: context)
    }
    public init(context: Context, settings: ParticleTrailSettings) {
        trailSettings = settings.normalized()
        super.init(context: context)
    }
    public required init(from decoder: any Decoder) throws {
        trailSettings = ((try? ParticleTrailSettings(from: decoder)) ?? .standard).normalized()
        try super.init(from: decoder)
    }
    override public var settings: (any NodeSettings)? { trailSettings }
    override public func apply(_ settings: any NodeSettings) {
        guard let settings = settings as? ParticleTrailSettings else { return }
        let normalized = settings.normalized()
        if normalized != trailSettings {
            trailSettings = normalized
            clearHistory()
        }
        performOnMainAsync { [weak self] in self?.settingsModelStorage?.refreshFromNode() }
        super.apply(settings)
    }
    private func clearHistory() {
        history.reset()
        latestPossibleSampleTime = nil
        lastTime = nil
        timeOrigin = nil
        resetWasHigh = false
        changed = true
    }
    override public func enableExecution(renderer: GraphRenderer) throws {
        kernel.compile(source: ParticleTrailHistory.source, functionNames: ParticleTrailHistory.functions, device: context.device)
        changed = true
        invalidatePresentation()
        try super.enableExecution(renderer: renderer)
    }
    override public func disableExecution(renderer: GraphRenderer) throws {
        clearHistory()
        kernel.release()
        outputPoints.send(nil)
        failure = nil
        try super.disableExecution(renderer: renderer)
    }
    override public func deriveStatuses() -> [NodeStatus] {
        (kernel.failure ?? failure).map { [.error($0)] } ?? []
    }
    override public func execute(renderer: GraphRenderer, executionInfo: GraphExecutionInfo,
                                 renderPassDescriptor: MTLRenderPassDescriptor, commandBuffer: MTLCommandBuffer) throws {
        let time = executionInfo.timing.time
        guard time.isFinite else { failure = "Particle Trail requires finite graph time"; outputPoints.send(nil); return }
        let inputsChanged = ports.contains(where: { $0.kind == .Inlet && $0.valueDidChange })
        guard changed || inputsChanged || (lastTime != time && latestPossibleSampleTime != nil) else { return }
        let reset = inputReset.value ?? false
        if (reset && !resetWasHigh) || (lastTime.map { time < $0 } ?? false) { clearHistory() }
        resetWasHigh = reset
        if timeOrigin == nil { timeOrigin = time }
        guard let pipelines = kernel.pipelines else { outputPoints.send(nil); return }
        let lifetime = inputLifetime.value ?? 2
        let distance = inputMinimumDistance.value ?? 0
        do {
            let points = try history.encode(points: inputPoints.value, settings: trailSettings,
                                            time: Float(time - (timeOrigin ?? time)),
                                            lifetime: lifetime.isFinite ? max(lifetime, 0) : 0,
                                            minimumDistance: distance.isFinite ? max(distance, 0) : 0,
                                            record: inputRecord.value ?? true, pipelines: pipelines,
                                            context: context, commandBuffer: commandBuffer)
            outputPoints.send(points, force: true)
            failure = nil
            changed = false
            lastTime = time
            if inputRecord.value == true, (inputPoints.value?.count ?? 0) > 0, lifetime > 0, lifetime.isFinite {
                latestPossibleSampleTime = time
            } else if let latest = latestPossibleSampleTime, time - latest >= Double(lifetime.isFinite ? max(lifetime, 0) : 0) {
                latestPossibleSampleTime = nil
            }
        } catch {
            failure = String(describing: error)
            outputPoints.send(nil)
            throw error
        }
    }

    private var settingsModelStorage: ParticleTrailSettingsModel?
    override public func providesSettingsView() -> Bool { true }
    override public func settingsView() -> AnyView {
        performOnMainSync {
            let model = settingsModelStorage ?? ParticleTrailSettingsModel(node: self)
            settingsModelStorage = model
            return AnyView(ParticleTrailSettingsView(model: model))
        }
    }
    override public var settingsSize: SettingsViewSize { .Medium }
}

@MainActor @Observable final class ParticleTrailSettingsModel {
    @ObservationIgnored private weak var node: ParticleTrailNode?
    var value: ParticleTrailSettings {
        didSet { if value != node?.trailSettings { node?.setSettings(value) } }
    }
    init(node: ParticleTrailNode) { self.node = node; self.value = node.trailSettings }
    func refreshFromNode() { if let node, value != node.trailSettings { value = node.trailSettings } }
}

struct ParticleTrailSettingsView: View {
    @Bindable var model: ParticleTrailSettingsModel
    var body: some View {
        Form {
            TextField("ID Attribute", text: $model.value.idAttribute)
            Stepper("Maximum Samples: \(model.value.maximumSamples)", value: $model.value.maximumSamples, in: 2...1024)
            Stepper("Maximum Particles: \(model.value.maximumParticles)", value: $model.value.maximumParticles, in: 1...4096)
            Picker("Missing Particles", selection: $model.value.missingParticles) {
                ForEach(ParticleTrailSettings.MissingParticles.allCases, id: \.self) { mode in Text(mode.rawValue).tag(mode) }
            }
            Text("Use unique, nonnegative IDs. Float IDs must be whole numbers no larger than 16,777,216. Integer IDs may reach 2,147,483,647. Changing settings clears history.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding()
    }
}
