//
//  StreamNoiseNode.swift
//  Fabric
//

import Foundation
import Metal
import Satin
import simd

/// Lygia's simplex noise sampled at each position on the GPU, at a point in time you give: a force
/// for particles, or a value to drive anything else. Positions and noise have the same number of
/// components, one to four, chosen in Settings. Wire Time from a clock to animate it, or drive it,
/// scrub it or interpolate it yourself. Curl noise swirls without bunching up, since it has no
/// sources or sinks.
public final class StreamNoiseNode: StrategyNode
{
    override public class var name: String { "Stream Noise" }
    override public class var nodeType: Node.NodeType { .Streams }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String { "Samples Lygia's simplex noise at each position on the GPU, one value per position with as many components, at Time: wire a clock to animate the field, or drive Time yourself. Curl swirls without bunching up, for particle forces. Choose 1 to 4 components in Settings." }

    override public class var strategyOptions: [any NodeStrategyOption] { [PortType.Float, PortType.Vector2, PortType.Vector3, PortType.Vector4] }
    override public class var defaultStrategy: (any NodeStrategyOption)? { PortType.Vector3 }

    override public class func registerPorts(context: Context) -> [(name: String, port: Port)]
    {
        super.registerPorts(context: context) + [
            ("inputFrequency", ParameterPort(parameter: FloatParameter("Frequency", 1, .inputfield, "How many features per unit: higher is finer"))),
            ("inputAmplitude", ParameterPort(parameter: FloatParameter("Amplitude", 1, .inputfield, "How strong the field is"))),
            ("inputTime", ParameterPort(parameter: FloatParameter("Time", 0, .inputfield, "Where in the field's motion to sample: the same Time gives the same field"))),
            ("inputCurl", ParameterPort(parameter: BoolParameter("Curl", true, .toggle, "Swirls without bunching up, rather than plain noise. With 4 components the first three swirl; with 1 it has no effect"))),
        ]
    }

    public var inputFrequency: ParameterPort<Float> { port(named: "inputFrequency") }
    public var inputAmplitude: ParameterPort<Float> { port(named: "inputAmplitude") }
    public var inputTime: ParameterPort<Float> { port(named: "inputTime") }
    public var inputCurl: ParameterPort<Bool> { port(named: "inputCurl") }

    public var elementType: PortType { strategyOption(as: PortType.self) ?? .Vector3 }

    private let operationKernel = StreamOperationKernel()
    /// The kernel compiled, so the next execution samples the field whatever the inputs say.
    private var kernelChanged = true

    // Resolved when the element type changes, so execution looks up nothing.
    private var resolvedPositions: (any GPUStreamPort)?
    private var resolvedNoise: (any GPUStreamPort)?

    override public func rebuildPorts(forStrategy strategy: (any NodeStrategyOption)?)
    {
        super.rebuildPorts(forStrategy: strategy)
        guard let elementType = strategy as? PortType else { return }

        let streamType = PortType.Stream(elementType: elementType)
        addOrReplaceDynamicPortPreservingIdentity(name: "inputPositions", displayName: "Positions", portType: streamType,
                                                  kind: .Inlet, description: "Where to sample the field")
        addOrReplaceDynamicPortPreservingIdentity(name: "outputNoise", displayName: "Noise", portType: streamType,
                                                  kind: .Outlet, description: "One value per position, with as many components")

        let portOrder = ["inputPositions", "inputFrequency", "inputAmplitude", "inputTime", "inputCurl", "outputNoise"]
        let reordered: [Port] = portOrder.compactMap { name in let port: Port? = findPort(named: name); return port }
        if reordered.count == self.ports.count { reorderPorts(reordered) }

        let positions: Port? = findPort(named: "inputPositions")
        let noise: Port? = findPort(named: "outputNoise")
        resolvedPositions = positions as? any GPUStreamPort
        resolvedNoise = noise as? any GPUStreamPort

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

    private struct StreamNoiseUniforms
    {
        var count: UInt32
        var curl: UInt32
        var time: Float
        var frequency: Float
        var amplitude: Float
        var reserved0: Float = 0
        var reserved1: Float = 0
        var reserved2: Float = 0
    }

    /// Lygia's simplex noise and curl noise, with Time as one more dimension so it moves the field
    /// smoothly rather than sliding it. Four components have no dimension left, so Time moves w.
    static func kernelSource(for elementType: PortType) -> String
    {
        StreamOperationKernel.source(
            inputs: [StreamKernelField(name: "positions", elementType: elementType)],
            uniforms: """
            struct StreamOperationUniforms {
                uint count;
                uint curl;
                float time;
                float frequency;
                float amplitude;
                float reserved0;
                float reserved1;
                float reserved2;
            };
            """,
            helpers: (StreamOperationKernel.lygiaSource("generative/curl.msl") ?? "") + curlInTwoDimensionsHelper,
            outputType: elementType,
            body: """
                const auto p = inputs.positions.read(id) * uniforms.frequency;
                const bool useCurl = uniforms.curl != 0;
            \(body(for: elementType))
            """)
    }

    private static func body(for elementType: PortType) -> String
    {
        switch elementType
        {
        case .Float:
            return "    value = uniforms.amplitude * snoise(float2(p, uniforms.time));"
        case .Vector2:
            return """
                const float3 q = float3(p, uniforms.time);
                value = uniforms.amplitude * (useCurl ? fabricCurl(q) : snoise3(q).xy);
            """
        case .Vector4:
            return """
                const float4 q = float4(p.xyz, p.w + uniforms.time);
                const float w = snoise(float4(q.w + 31.7, q.z - 61.3, q.y + 17.9, q.x - 7.1));
                value = uniforms.amplitude * float4(useCurl ? curl(q) : snoise3(q), w);
            """
        default:
            return """
                const float4 q = float4(p, uniforms.time);
                value = uniforms.amplitude * (useCurl ? curl(q) : snoise3(q));
            """
        }
    }

    /// Curl in the plane of xy, with Time as z: the field of `snoise` turned a quarter, so it
    /// swirls without bunching up. Normalized, as Lygia's curl is.
    private static let curlInTwoDimensionsHelper = """

    float2 fabricCurl(float3 p) {
        const float e = 0.1;
        const float dx = snoise(p + float3(e, 0.0, 0.0)) - snoise(p - float3(e, 0.0, 0.0));
        const float dy = snoise(p + float3(0.0, e, 0.0)) - snoise(p - float3(0.0, e, 0.0));
        return normalize(float2(dy, -dx) / (2.0 * e));
    }

    """

    // MARK: Execute

    override public func execute(renderer: GraphRenderer,
                                 executionInfo: GraphExecutionInfo,
                                 renderPassDescriptor: MTLRenderPassDescriptor,
                                 commandBuffer: MTLCommandBuffer) throws
    {
        guard let output = resolvedNoise else { return }
        guard let count = resolvedPositions?.currentStream?.count else
        {
            output.clearStream()
            return
        }

        // The field depends only on its inputs, Time included.
        let kernelJustChanged = kernelChanged
        kernelChanged = false
        let inputsChanged = ports.contains { $0.kind == .Inlet && $0.valueDidChange }
        guard kernelJustChanged || inputsChanged || output.currentStream == nil else { return }

        var uniforms = StreamNoiseUniforms(count: UInt32(count.capacity),
                                           curl: (inputCurl.value ?? true) ? 1 : 0,
                                           time: inputTime.value ?? 0,
                                           frequency: inputFrequency.value ?? 1,
                                           amplitude: inputAmplitude.value ?? 1)
        try operationKernel.encode(uniforms: &uniforms, inputs: [resolvedPositions], count: .init(count), outputType: elementType, output: output,
                                   label: "Stream Noise", commandBuffer: commandBuffer, allocator: context.gpuAllocator)
    }
}
