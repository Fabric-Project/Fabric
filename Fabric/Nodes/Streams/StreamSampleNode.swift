//
//  StreamSampleNode.swift
//  Fabric
//

import Foundation
import Metal
import Satin
import simd

/// How Stream Sample reads between elements.
public enum StreamSampleInterpolation: String, CaseIterable
{
    case nearest = "Nearest"
    case linear = "Linear"

    var kernelIndex: UInt32 { UInt32(Self.allCases.firstIndex(of: self) ?? 0) }
}

/// What Stream Sample does with a position outside 0 to 1.
public enum StreamSampleEdge: String, CaseIterable
{
    case clamp = "Clamp"
    case wrap = "Wrap"

    var kernelIndex: UInt32 { UInt32(Self.allCases.firstIndex(of: self) ?? 0) }
}

/// Reads a stream at fractional positions on the GPU: one Result element per element of Position,
/// 0 the first element of Source and 1 its last.
public final class StreamSampleNode: StrategyNode
{
    override public class var name: String { "Stream Sample" }
    override public class var nodeType: Node.NodeType { .Streams }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String { "Reads Source at each element of Position on the GPU, one Result element per position: 0 is Source's first element and 1 its last. Nearest takes the closest element, Linear blends the two around it. Clamp holds the ends outside 0 to 1; Wrap repeats Source, its last element blending back to its first. An empty Source gives zeros. Choose the element type in Settings." }

    override public class var strategyOptions: [any NodeStrategyOption] { [PortType.Float, PortType.Vector2, PortType.Vector3, PortType.Vector4] }

    override public class func registerPorts(context: Context) -> [(name: String, port: Port)]
    {
        super.registerPorts(context: context) + [
            ("inputInterpolation", ParameterPort(parameter: StringParameter("Interpolation", StreamSampleInterpolation.linear.rawValue,
                                                                            StreamSampleInterpolation.allCases.map(\.rawValue), .dropdown,
                                                                            "Nearest takes the closest element; Linear blends the two around the position"))),
            ("inputEdge", ParameterPort(parameter: StringParameter("Edge", StreamSampleEdge.clamp.rawValue,
                                                                   StreamSampleEdge.allCases.map(\.rawValue), .dropdown,
                                                                   "Clamp holds the first and last elements outside 0 to 1; Wrap repeats Source"))),
        ]
    }

    public var inputInterpolation: ParameterPort<String> { port(named: "inputInterpolation") }
    public var inputEdge: ParameterPort<String> { port(named: "inputEdge") }

    public var interpolation: StreamSampleInterpolation
    {
        get { StreamSampleInterpolation(rawValue: inputInterpolation.value ?? "") ?? .linear }
        set { inputInterpolation.value = newValue.rawValue }
    }

    public var edge: StreamSampleEdge
    {
        get { StreamSampleEdge(rawValue: inputEdge.value ?? "") ?? .clamp }
        set { inputEdge.value = newValue.rawValue }
    }

    public var elementType: PortType { strategyOption(as: PortType.self) ?? .Float }

    private let operationKernel = StreamOperationKernel()
    private var kernelChanged = true

    // Resolved when the element type changes, so execution looks up nothing.
    private var resolvedInputs: [(any GPUStreamPort)?] = []
    private var resolvedOutput: (any GPUStreamPort)?

    override public func rebuildPorts(forStrategy strategy: (any NodeStrategyOption)?)
    {
        super.rebuildPorts(forStrategy: strategy)
        guard let elementType = strategy as? PortType else { return }

        addOrReplaceDynamicPortPreservingIdentity(name: "inputSource", displayName: "Source", portType: .Stream(elementType: elementType),
                                                  kind: .Inlet, description: "The stream to read from")
        addOrReplaceDynamicPortPreservingIdentity(name: "inputPosition", displayName: "Position", portType: .Stream(elementType: .Float),
                                                  kind: .Inlet, description: "Where to read Source, 0 its first element and 1 its last; one Result element per position")
        addOrReplaceDynamicPortPreservingIdentity(name: "outputStream", displayName: "Result", portType: .Stream(elementType: elementType),
                                                  kind: .Outlet, description: "Source read at each element of Position")

        let portOrder = ["inputInterpolation", "inputEdge", "inputSource", "inputPosition", "outputStream"]
        let reordered: [Port] = portOrder.compactMap { name in let port: Port? = findPort(named: name); return port }
        if reordered.count == self.ports.count { reorderPorts(reordered) }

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

    private struct StreamSampleUniforms
    {
        var count: UInt32
        var interpolation: UInt32
        var edge: UInt32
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
                uint reserved0;
            };
            """,
            helpers: "",
            outputType: elementType,
            body: """
                const uint sourceCount = inputs.source.count();
                if (sourceCount == 0) {
                    value = \(type)(0.0);
                } else {
                    const float position = inputs.position.read(id);
                    const bool wrap = uniforms.edge == \(StreamSampleEdge.wrap.kernelIndex);
                    // Wrapping, the last element blends back to the first, so the period is the count.
                    const float x = wrap ? fract(position) * float(sourceCount) : saturate(position) * float(sourceCount - 1);
                    const float lower = floor(x);
                    const uint first = wrap ? uint(lower) % sourceCount : min(uint(lower), sourceCount - 1);
                    if (uniforms.interpolation == \(StreamSampleInterpolation.nearest.kernelIndex)) {
                        const uint nearest = wrap ? uint(floor(x + 0.5)) % sourceCount : min(uint(floor(x + 0.5)), sourceCount - 1);
                        value = inputs.source.read(nearest);
                    } else {
                        const uint second = wrap ? (first + 1) % sourceCount : min(first + 1, sourceCount - 1);
                        value = mix(inputs.source.read(first), inputs.source.read(second), x - lower);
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

        // Position sets the count; an unwired Source reads as empty, so gives zeros.
        guard let count = resolvedInputs.first??.currentStream?.count else
        {
            output.clearStream()
            return
        }

        var uniforms = StreamSampleUniforms(count: UInt32(count.capacity), interpolation: interpolation.kernelIndex, edge: edge.kernelIndex)
        try operationKernel.encode(uniforms: &uniforms, inputs: resolvedInputs, count: count, outputType: elementType, output: output,
                                   label: "Stream Sample", commandBuffer: commandBuffer, allocator: context.gpuAllocator)
    }
}
