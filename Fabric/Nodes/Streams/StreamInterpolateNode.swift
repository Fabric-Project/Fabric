//
//  StreamInterpolateNode.swift
//  Fabric
//

import Foundation
import Metal
import Satin
import SwiftUI
import simd

/// How Stream Interpolate reads between elements.
public enum StreamInterpolation: String, CaseIterable
{
    /// The closest element.
    case nearest = "Nearest"
    /// The two elements around the position, blended.
    case linear = "Linear"
    /// A smooth curve through every element, from the two on each side (a cardinal spline).
    case cubic = "Cubic"
    /// A smoother curve near, but not through, the elements, from the two on each side.
    case bSpline = "B-Spline"

    var kernelIndex: UInt32 { UInt32(Self.allCases.firstIndex(of: self) ?? 0) }
}

/// What Stream Interpolate does with a position outside 0 to 1.
public enum StreamInterpolateEdge: String, CaseIterable
{
    case clamp = "Clamp"
    case wrap = "Wrap"

    var kernelIndex: UInt32 { UInt32(Self.allCases.firstIndex(of: self) ?? 0) }
}

/// Reads a stream at fractional positions on the GPU: one Result element per element of Position,
/// 0 the first element of Source and 1 its last.
public final class StreamInterpolateNode: StrategyNode
{
    override public class var name: String { "Stream Interpolate" }
    override public class var nodeType: Node.NodeType { .Streams }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String { "Reads Source at each element of Position on the GPU, one Result element per position: 0 is Source's first element and 1 its last. Position is a stream, or one value giving a one-element Result, chosen in Settings. Nearest takes the closest element; Linear blends the two around it; Cubic draws a smooth curve through every element, Tension 0 a Catmull-Rom curve and 1 easing in and out of each element; B-Spline draws a smoother curve that passes near the elements rather than through them. Easing reshapes the way from one element to the next. Clamp holds the ends outside 0 to 1; Wrap repeats Source, its last element leading back to its first. An empty Source gives zeros. Choose the element type in Settings." }

    override public class var strategyOptions: [any NodeStrategyOption] { [PortType.Float, PortType.Vector2, PortType.Vector3, PortType.Vector4] }

    override public class func registerPorts(context: Context) -> [(name: String, port: Port)]
    {
        super.registerPorts(context: context) + [
            ("inputInterpolation", ParameterPort(parameter: StringParameter("Interpolation", StreamInterpolation.linear.rawValue,
                                                                            StreamInterpolation.allCases.map(\.rawValue), .dropdown,
                                                                            "Nearest takes the closest element; Linear blends the two around the position; Cubic curves smoothly through every element; B-Spline curves more smoothly, near the elements"))),
            ("inputEasing", ParameterPort(parameter: StringParameter("Easing", Easing.linear.title(), TweenEasing.titles, .dropdown,
                                                                     "Reshapes the way from one element to the next; Linear leaves it as the interpolation draws it"))),
            ("inputTension", ParameterPort(parameter: FloatParameter("Tension", 0, -1, 1, .slider,
                                                                     "Cubic only: 0 is a Catmull-Rom curve, 1 eases in and out of each element, below 0 swings wider"))),
            ("inputEdge", ParameterPort(parameter: StringParameter("Edge", StreamInterpolateEdge.clamp.rawValue,
                                                                   StreamInterpolateEdge.allCases.map(\.rawValue), .dropdown,
                                                                   "Clamp holds the first and last elements outside 0 to 1; Wrap repeats Source"))),
        ]
    }

    public var inputInterpolation: ParameterPort<String> { port(named: "inputInterpolation") }
    public var inputEasing: ParameterPort<String> { port(named: "inputEasing") }
    public var inputTension: ParameterPort<Float> { port(named: "inputTension") }
    public var inputEdge: ParameterPort<String> { port(named: "inputEdge") }

    public var interpolation: StreamInterpolation
    {
        get { StreamInterpolation(rawValue: inputInterpolation.value ?? "") ?? .linear }
        set { inputInterpolation.value = newValue.rawValue }
    }

    public var easing: Easing
    {
        get { TweenEasing.map[inputEasing.value ?? ""] ?? .linear }
        set { inputEasing.value = newValue.title() }
    }

    public var tension: Float
    {
        get { inputTension.value ?? 0 }
        set { inputTension.value = newValue }
    }

    public var edge: StreamInterpolateEdge
    {
        get { StreamInterpolateEdge(rawValue: inputEdge.value ?? "") ?? .clamp }
        set { inputEdge.value = newValue.rawValue }
    }

    public var elementType: PortType { strategyOption(as: PortType.self) ?? .Float }

    /// The key of Position's source in the settings' sources.
    public static let positionKey = "position"

    /// Where Position comes from: a stream, one Result element per position, or one value, read
    /// as a one-element Result. A setting, as it changes the ports.
    public private(set) var positionSource: StreamOperandSource

    public required init(context: Context)
    {
        self.positionSource = .stream
        super.init(context: context)
    }

    override public init(context: Context, initialStrategy: String)
    {
        self.positionSource = .stream
        super.init(context: context, initialStrategy: initialStrategy)
    }

    public init(context: Context, positionSource: StreamOperandSource, initialStrategy: String)
    {
        self.positionSource = positionSource
        super.init(context: context, initialStrategy: initialStrategy)
    }

    public convenience init(context: Context, settings: StreamOperandSettings)
    {
        self.init(context: context, positionSource: settings.sources[Self.positionKey] ?? .stream, initialStrategy: settings.strategy)
    }

    private enum InterpolateCodingKeys: String, CodingKey
    {
        case sources
    }

    public required init(from decoder: any Decoder) throws
    {
        let container = try decoder.container(keyedBy: InterpolateCodingKeys.self)
        let sources = try container.decodeIfPresent([String: StreamOperandSource].self, forKey: .sources) ?? [:]
        self.positionSource = sources[Self.positionKey] ?? .stream
        try super.init(from: decoder)
    }

    override public var settings: (any NodeSettings)?
    {
        StreamOperandSettings(strategy: strategyName, sources: [Self.positionKey: positionSource])
    }

    override public func apply(_ settings: any NodeSettings)
    {
        guard let settings = settings as? StreamOperandSettings else { return }
        positionSource = settings.sources[Self.positionKey] ?? .stream
        // Rebuilds the ports for the source too.
        super.apply(settings)
        performOnMainAsync { [weak self] in self?._positionModelStorage?.refreshFromNode() }
    }

    /// Changes where Position comes from and keeps the element type.
    public func setPositionSource(_ source: StreamOperandSource)
    {
        setSettings(StreamOperandSettings(strategy: strategyName, sources: [Self.positionKey: source]))
    }

    private let operationKernel = StreamOperationKernel()
    private var kernelChanged = true
    // Resolved when the element type changes, so execution looks up nothing.
    private var resolvedInputs: [(any GPUStreamPort)?] = []
    private var resolvedOutput: (any GPUStreamPort)?
    private var resolvedPositionValue: ParameterPort<Float>?

    override public func rebuildPorts(forStrategy strategy: (any NodeStrategyOption)?)
    {
        super.rebuildPorts(forStrategy: strategy)
        guard let elementType = strategy as? PortType else { return }

        addOrReplaceDynamicPortPreservingIdentity(name: "inputSource", displayName: "Source", portType: .Stream(elementType: elementType),
                                                  kind: .Inlet, description: "The stream to read from")
        switch positionSource
        {
        case .stream:
            if let port: Port = findPort(named: "inputPositionValue") { removePort(port) }
            addOrReplaceDynamicPortPreservingIdentity(name: "inputPosition", displayName: "Position", portType: .Stream(elementType: .Float),
                                                      kind: .Inlet, description: "Where to read Source, 0 its first element and 1 its last; one Result element per position")
        case .value:
            if let port: Port = findPort(named: "inputPosition") { removePort(port) }
            addOrReplaceDynamicPortPreservingIdentity(name: "inputPositionValue", displayName: "Position", portType: .Float,
                                                      kind: .Inlet, description: "Where to read Source, 0 its first element and 1 its last; a one-element Result")
        }
        addOrReplaceDynamicPortPreservingIdentity(name: "outputStream", displayName: "Result", portType: .Stream(elementType: elementType),
                                                  kind: .Outlet, description: "Source read at each element of Position")

        let portOrder = ["inputSource", "inputPosition", "inputPositionValue", "inputInterpolation", "inputEasing", "inputTension", "inputEdge", "outputStream"]
        let reordered: [Port] = portOrder.compactMap { name in let port: Port? = findPort(named: name); return port }
        if reordered.count == self.ports.count { reorderPorts(reordered) }

        let positionValue: Port? = findPort(named: "inputPositionValue")
        resolvedPositionValue = positionValue as? ParameterPort<Float>
        resolvedInputs = ["inputPosition", "inputSource"].map { name in let port: Port? = findPort(named: name); return port as? any GPUStreamPort }
        let output: Port? = findPort(named: "outputStream")
        resolvedOutput = output as? any GPUStreamPort
        if executionState != .disabled { compileKernel() }
    }

    // MARK: Kernel

    private func compileKernel()
    {
        operationKernel.compile(source: Self.kernelSource(for: elementType), device: context.device)
        kernelChanged = true
        invalidatePresentation()
    }

    override public func enableExecution(renderer: GraphRenderer) throws
    {
        compileKernel()
        try super.enableExecution(renderer: renderer)
    }

    override public func disableExecution(renderer: GraphRenderer) throws
    {
        operationKernel.release()
        try super.disableExecution(renderer: renderer)
    }

    override public func deriveStatuses() -> [NodeStatus] { operationKernel.failure.map { [NodeStatus.error($0)] } ?? [] }

    private struct StreamInterpolateUniforms
    {
        var count: UInt32
        var interpolation: UInt32
        var edge: UInt32
        var easing: UInt32
        var tension: Float
        /// Position when it is a value, read when `positionFromValue` is 1.
        var positionValue: Float
        var positionFromValue: UInt32
        var reserved0: UInt32 = 0
    }

    static func kernelSource(for elementType: PortType) -> String
    {
        let type = StreamKernel.metalType(elementType)
        let fields = [StreamKernelField(name: "position", elementType: .Float), StreamKernelField(name: "source", elementType: elementType)]
        return StreamOperationKernel.source(
            inputs: fields,
            uniforms: """
            struct StreamOperationUniforms {
                uint count;
                uint interpolation;
                uint edge;
                uint easing;
                float tension;
                float positionValue;
                uint positionFromValue;
                uint reserved0;
            };
            """,
            helpers: """
            \(TweenEasing.metalSource ?? "")

            \(TweenEasing.metalSelector(named: "fabricInterpolateEase"))

            // Element `index` of `count`: repeated when wrapping, else the nearest end.
            inline uint fabricInterpolateIndex(int index, uint count, bool wrap) {
                const int elementCount = int(count);
                return wrap ? uint(((index % elementCount) + elementCount) % elementCount) : uint(clamp(index, 0, elementCount - 1));
            }
            """,
            outputType: elementType,
            body: """
                const uint sourceCount = inputs.source.count();
                if (sourceCount == 0) {
                    value = \(type)(0.0);
                } else {
                    const float position = uniforms.positionFromValue != 0 ? uniforms.positionValue : inputs.position.read(id);
                    const bool wrap = uniforms.edge == \(StreamInterpolateEdge.wrap.kernelIndex);
                    // Wrapping, the last element leads back to the first, so the period is the count.
                    const float x = wrap ? fract(position) * float(sourceCount) : saturate(position) * float(sourceCount - 1);
                    const float lower = floor(x);
                    const int first = int(lower);
                    if (uniforms.interpolation == \(StreamInterpolation.nearest.kernelIndex)) {
                        value = inputs.source.read(fabricInterpolateIndex(int(floor(x + 0.5)), sourceCount, wrap));
                    } else {
                        const float t = fabricInterpolateEase(uniforms.easing, x - lower);
                        const \(type) p1 = inputs.source.read(fabricInterpolateIndex(first, sourceCount, wrap));
                        const \(type) p2 = inputs.source.read(fabricInterpolateIndex(first + 1, sourceCount, wrap));
                        if (uniforms.interpolation == \(StreamInterpolation.linear.kernelIndex)) {
                            value = mix(p1, p2, t);
                        } else {
                            const \(type) p0 = inputs.source.read(fabricInterpolateIndex(first - 1, sourceCount, wrap));
                            const \(type) p3 = inputs.source.read(fabricInterpolateIndex(first + 2, sourceCount, wrap));
                            const float t2 = t * t;
                            const float t3 = t2 * t;
                            if (uniforms.interpolation == \(StreamInterpolation.cubic.kernelIndex)) {
                                // Cardinal spline: Hermite through p1 and p2, tangents scaled by 1 - tension.
                                const float scale = 0.5 * (1.0 - uniforms.tension);
                                const \(type) tangent1 = (p2 - p0) * scale;
                                const \(type) tangent2 = (p3 - p1) * scale;
                                value = p1 * (2.0 * t3 - 3.0 * t2 + 1.0) + tangent1 * (t3 - 2.0 * t2 + t)
                                      + p2 * (3.0 * t2 - 2.0 * t3) + tangent2 * (t3 - t2);
                            } else {
                                // Uniform cubic B-spline.
                                const float u = 1.0 - t;
                                value = (p0 * (u * u * u) + p1 * (3.0 * t3 - 6.0 * t2 + 4.0)
                                       + p2 * (-3.0 * t3 + 3.0 * t2 + 3.0 * t + 1.0) + p3 * t3) / 6.0;
                            }
                        }
                    }
                }
            """)
    }

    // MARK: Execute

    override public func execute(renderer: GraphRenderer,
                                 executionInfo: GraphExecutionInfo,
                                 renderPassDescriptor: MTLRenderPassDescriptor,
                                 commandBuffer: MTLCommandBuffer) throws
    {
        let kernelJustChanged = kernelChanged
        kernelChanged = false
        let inputsChanged = ports.contains { $0.kind == .Inlet && $0.valueDidChange }
        guard kernelJustChanged || inputsChanged, let output = resolvedOutput else { return }

        // Position sets the count, one element for a value; an unwired Source reads as empty, so gives zeros.
        let count: GPUStreamCount
        switch positionSource
        {
        case .value:
            count = .known(1)
        case .stream:
            guard let streamCount = resolvedInputs.first??.currentStream?.count else
            {
                output.clearStream()
                return
            }
            count = streamCount
        }

        let easingIndex = UInt32(Easing.allCases.firstIndex(of: easing) ?? 0)
        var uniforms = StreamInterpolateUniforms(count: UInt32(count.capacity), interpolation: interpolation.kernelIndex, edge: edge.kernelIndex,
                                                 easing: easingIndex, tension: tension,
                                                 positionValue: resolvedPositionValue?.value ?? 0,
                                                 positionFromValue: positionSource == .value ? 1 : 0)
        try operationKernel.encode(uniforms: &uniforms, inputs: resolvedInputs, count: count, outputType: elementType, output: output,
                                   label: Self.name, commandBuffer: commandBuffer, allocator: context.gpuAllocator)
    }

    // MARK: Settings view

    override public var settingsSize: SettingsViewSize { .Small }

    override public func settingsView() -> AnyView
    {
        performOnMainSync { AnyView(StreamInterpolateSettingsView(node: self, model: positionModel)) }
    }

    @MainActor
    @Observable final class PositionModel
    {
        private(set) var positionSource: StreamOperandSource
        private weak var node: StreamInterpolateNode?

        init(node: StreamInterpolateNode)
        {
            self.node = node
            self.positionSource = node.positionSource
        }

        func setPositionSource(_ source: StreamOperandSource)
        {
            node?.setPositionSource(source)
        }

        func refreshFromNode()
        {
            guard let node else { return }
            positionSource = node.positionSource
        }
    }

    /// Nil until a settings view asks for it.
    private var _positionModelStorage: PositionModel?

    var positionModel: PositionModel
    {
        performOnMainSync
        {
            if let model = _positionModelStorage { return model }
            let model = PositionModel(node: self)
            _positionModelStorage = model
            return model
        }
    }
}

private struct StreamInterpolateSettingsView: View
{
    let node: StreamInterpolateNode
    @Bindable var model: StreamInterpolateNode.PositionModel

    var body: some View
    {
        VStack(alignment: .leading)
        {
            StrategyPickerView(model: node.strategySettingsModel)

            Picker("Position Source", selection: Binding(get: { model.positionSource }, set: { model.setPositionSource($0) }))
            {
                ForEach(StreamOperandSource.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .controlSize(.small)
        }
        .padding()
    }
}
