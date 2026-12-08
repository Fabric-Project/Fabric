//
//  StreamPairwiseDistanceNode.swift
//  Fabric
//

import Foundation
import Metal
import Satin
import simd

/// One distance per element on the GPU, between A's element and B's at the same index: Euclidean,
/// Manhattan, or Cosine (one minus the cosine of the angle between them), as Pairwise Distance
/// Array computes them. The metric is a uniform, so changing it compiles nothing.
public final class StreamPairwiseDistanceNode: StrategyNode
{
    override public class var name: String { "Stream Pairwise Distance" }
    override public class var nodeType: Node.NodeType { .Streams }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String { "Computes the distance between A's and B's elements at each index on the GPU: Euclidean, Manhattan, or Cosine (one minus the cosine of the angle between them, 0 when either is zero). The longer of A and B sets the count: the shorter repeats its last element, so a one-element B is a distance to one point. An empty or unwired input is zero. Choose the element type in Settings." }

    /// A and B, by their position among the counts combined.
    private static let inputNames = ["A", "B"]

    override public class var strategyOptions: [any NodeStrategyOption] { [PortType.Float, PortType.Vector2, PortType.Vector3, PortType.Vector4] }

    override public class func registerPorts(context: Context) -> [(name: String, port: Port)]
    {
        super.registerPorts(context: context) + [
            ("inputMetric", metricParameter("How to measure the distance")),
            ("outputDistances", NodePort<GPUStream<Float>>(name: "Distances", kind: .Outlet, description: "One distance per element")),
        ]
    }

    public var inputMetric: ParameterPort<String> { port(named: "inputMetric") }
    public var outputDistances: NodePort<GPUStream<Float>> { port(named: "outputDistances") }

    public var elementType: PortType { strategyOption(as: PortType.self) ?? .Float }

    private let operationKernel = StreamOperationKernel()
    private var kernelChanged = true

    // Resolved when the element type changes, so execution looks up nothing.
    private var resolvedInputs: [(any GPUStreamPort)?] = []

    private struct PairwiseDistanceUniforms
    {
        var count: UInt32
        var metric: UInt32
        var reserved0: UInt32 = 0
        var reserved1: UInt32 = 0
    }

    override public func rebuildPorts(forStrategy strategy: (any NodeStrategyOption)?)
    {
        super.rebuildPorts(forStrategy: strategy)
        guard let elementType = strategy as? PortType else { return }

        let streamType = PortType.Stream(elementType: elementType)
        addOrReplaceDynamicPortPreservingIdentity(name: "inputA", displayName: "A", portType: streamType,
                                                  kind: .Inlet, description: "One distance is measured from each element")
        addOrReplaceDynamicPortPreservingIdentity(name: "inputB", displayName: "B", portType: streamType,
                                                  kind: .Inlet, description: "To the element at the same index")
        let portOrder = ["inputA", "inputB", "inputMetric", "outputDistances"]
        let reordered: [Port] = portOrder.compactMap { name in let port: Port? = findPort(named: name); return port }
        if reordered.count == ports.count { reorderPorts(reordered) }

        resolvedInputs = ["inputA", "inputB"].map { name in let port: Port? = findPort(named: name); return port as? any GPUStreamPort }
        if executionState != .disabled { compileKernel() }
    }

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

    /// Why the last execution sent nothing, other than a kernel that didn't compile.
    private var executionStatus: NodeStatus?

    override public func deriveStatuses() -> [NodeStatus]
    {
        [operationKernel.failure.map { NodeStatus.error($0) }, executionStatus].compactMap { $0 }
    }

    private func setExecutionStatus(_ status: NodeStatus?)
    {
        guard status != executionStatus else { return }
        executionStatus = status
        invalidatePresentation()
    }

    override public func execute(renderer: GraphRenderer,
                                 executionInfo: GraphExecutionInfo,
                                 renderPassDescriptor: MTLRenderPassDescriptor,
                                 commandBuffer: MTLCommandBuffer) throws
    {
        let kernelJustChanged = kernelChanged
        kernelChanged = false
        let inputsChanged = ports.contains { $0.kind == .Inlet && $0.valueDidChange }
        guard kernelJustChanged || inputsChanged else { return }

        guard let combined = GPUStreamCount.combined(resolvedInputs.map { $0?.currentStream?.count }) else
        {
            setExecutionStatus(nil)
            outputDistances.send(nil)
            return
        }
        setExecutionStatus(combined.difference.map {
            .warning($0.warning(shorterName: Self.inputNames[$0.shorter], longerName: Self.inputNames[$0.longer]))
        })

        let metric: UInt32
        switch currentMetric(from: inputMetric)
        {
        case .euclidean: metric = 0
        case .manhattan: metric = 1
        case .cosine: metric = 2
        }
        var uniforms = PairwiseDistanceUniforms(count: UInt32(combined.capacity), metric: metric)
        try operationKernel.encode(uniforms: &uniforms, inputs: resolvedInputs, count: combined, outputType: .Float, output: outputDistances,
                                   label: "Stream Pairwise Distance", commandBuffer: commandBuffer, allocator: context.gpuAllocator)
    }

    static func kernelSource(for elementType: PortType) -> String
    {
        let type = StreamKernel.metalType(elementType)
        return StreamOperationKernel.source(
            inputs: [StreamKernelField(name: "a", elementType: elementType),
                     StreamKernelField(name: "b", elementType: elementType)],
            uniforms: """
            struct StreamOperationUniforms {
                uint count;
                uint metric;
                uint reserved0;
                uint reserved1;
            };
            """,
            helpers: """
            // Every element type as a float4, its missing components zero, which no metric counts.
            float4 fabricAsFloat4(float v) { return float4(v, 0.0, 0.0, 0.0); }
            float4 fabricAsFloat4(float2 v) { return float4(v, 0.0, 0.0); }
            float4 fabricAsFloat4(float3 v) { return float4(v, 0.0); }
            float4 fabricAsFloat4(float4 v) { return v; }
            """,
            outputType: .Float,
            body: """
                const float4 a = fabricAsFloat4(fabricOperand(inputs.a, id, \(type)(0.0)));
                const float4 b = fabricAsFloat4(fabricOperand(inputs.b, id, \(type)(0.0)));
                if (uniforms.metric == 1) {
                    value = dot(abs(a - b), float4(1.0));
                } else if (uniforms.metric == 2) {
                    const float lengths = length(a) * length(b);
                    value = lengths > 0.0 ? 1.0 - dot(a, b) / lengths : 0.0;
                } else {
                    value = distance(a, b);
                }
            """)
    }
}
