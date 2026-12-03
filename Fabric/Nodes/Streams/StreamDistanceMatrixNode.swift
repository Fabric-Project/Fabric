//
//  StreamDistanceMatrixNode.swift
//  Fabric
//

import Foundation
import Metal
import Satin
import simd
import SwiftUI

/// The settings of a Stream Distance Matrix: the element type, as the strategy, and the most pairs
/// it measures.
public struct StreamDistanceMatrixSettings: StrategySettings
{
    public var strategy: String
    public var maximumPairs: Int

    public init(strategy: String, maximumPairs: Int)
    {
        self.strategy = strategy
        self.maximumPairs = maximumPairs
    }
}

/// Every unique pair of a stream's elements on the GPU: the condensed distance matrix, its upper
/// triangle, one distance per pair (i, j) with i < j, in order (0, 1), (0, 2) … (1, 2) …, with each
/// pair's two indices. Compact the pairs by distance and gather positions by First and Second to
/// connect every pair of points that are close. Pairs grow with the square of the count, so the
/// Maximum Pairs setting caps them: a larger stream is measured up to the elements it allows.
public final class StreamDistanceMatrixNode: StrategyNode
{
    override public class var name: String { "Stream Distance Matrix" }
    override public class var nodeType: Node.NodeType { .Streams }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String { "Measures every unique pair of a stream's elements on the GPU, the upper triangle of the distance matrix: one distance per pair (i, j) with i < j, n × (n − 1) / 2 of them, with each pair's First and Second index. Stream Compact the pairs by distance, then Stream Gather positions by First and Second and Stream Interleave them to connect every close pair with lines. Pairs grow with the square of the count: past Maximum Pairs, only the first elements it allows are measured, with a warning. Choose the element type and Maximum Pairs in Settings." }

    override public class var strategyOptions: [any NodeStrategyOption] { [PortType.Float, PortType.Vector2, PortType.Vector3, PortType.Vector4] }

    override public class func registerPorts(context: Context) -> [(name: String, port: Port)]
    {
        super.registerPorts(context: context) + [
            ("inputMetric", metricParameter("How to measure each pair's distance")),
            ("outputDistances", NodePort<GPUStream<Float>>(name: "Distances", kind: .Outlet, description: "One distance per unique pair")),
            ("outputFirst", NodePort<GPUStream<Int>>(name: "First", kind: .Outlet, description: "Each pair's first index, i")),
            ("outputSecond", NodePort<GPUStream<Int>>(name: "Second", kind: .Outlet, description: "Each pair's second index, j, always above i")),
        ]
    }

    public var inputMetric: ParameterPort<String> { port(named: "inputMetric") }
    public var outputDistances: NodePort<GPUStream<Float>> { port(named: "outputDistances") }
    public var outputFirst: NodePort<GPUStream<Int>> { port(named: "outputFirst") }
    public var outputSecond: NodePort<GPUStream<Int>> { port(named: "outputSecond") }

    public var elementType: PortType { strategyOption(as: PortType.self) ?? .Vector3 }

    public static let defaultMaximumPairs = 4_000_000
    /// Pair indices are 32-bit on the GPU.
    public static let largestMaximumPairs = Int(UInt32.max)
    /// Distances, First and Second: four bytes each per pair.
    public static let bytesPerPair = 12

    /// Changed by apply(_:), through setMaximumPairs(_:) or setSettings(_:).
    public private(set) var maximumPairs: Int = StreamDistanceMatrixNode.defaultMaximumPairs
    {
        didSet
        {
            guard oldValue != maximumPairs else { return }
            kernelChanged = true
            performOnMainAsync { [weak self] in self?._maximumPairsModelStorage?.refreshFromNode() }
        }
    }

    /// The most elements whose pairs fit in `pairs`: n with n × (n − 1) / 2 ≤ pairs.
    public static func elementCount(withinPairs pairs: Int) -> Int
    {
        guard pairs > 0 else { return 1 }
        var elements = Int((1 + (1 + 8 * Double(pairs)).squareRoot()) / 2)
        while elements * (elements - 1) / 2 > pairs { elements -= 1 }
        while (elements + 1) * elements / 2 <= pairs { elements += 1 }
        return elements
    }

    static func clampedMaximumPairs(_ pairs: Int) -> Int
    {
        max(0, min(pairs, largestMaximumPairs))
    }

    private let kernel = ComputeKernel()
    private var kernelChanged = true
    private var executionStatus: NodeStatus?
    // Resolved when the element type changes, so execution looks up nothing.
    private var resolvedInput: (any GPUStreamPort)?

    private enum DistanceMatrixCodingKeys: String, CodingKey
    {
        case maximumPairs
    }

    public required init(context: Context)
    {
        super.init(context: context)
    }

    // Overridden with every other designated init, so init(context:strategy:) is still inherited.
    override public init(context: Context, initialStrategy: String)
    {
        super.init(context: context, initialStrategy: initialStrategy)
    }

    public init(context: Context, maximumPairs: Int, initialStrategy: String)
    {
        self.maximumPairs = Self.clampedMaximumPairs(maximumPairs)
        super.init(context: context, initialStrategy: initialStrategy)
    }

    public convenience init(context: Context, settings: StreamDistanceMatrixSettings)
    {
        self.init(context: context, maximumPairs: settings.maximumPairs, initialStrategy: settings.strategy)
    }

    public required init(from decoder: any Decoder) throws
    {
        let container = try decoder.container(keyedBy: DistanceMatrixCodingKeys.self)
        maximumPairs = Self.clampedMaximumPairs(try container.decodeIfPresent(Int.self, forKey: .maximumPairs) ?? Self.defaultMaximumPairs)
        try super.init(from: decoder)
    }

    override public var settings: (any NodeSettings)? { StreamDistanceMatrixSettings(strategy: strategyName, maximumPairs: maximumPairs) }

    override public func apply(_ settings: any NodeSettings)
    {
        guard let settings = settings as? StreamDistanceMatrixSettings else { return }
        maximumPairs = Self.clampedMaximumPairs(settings.maximumPairs)
        super.apply(settings)
    }

    /// Changes the most pairs measured and keeps the element type.
    public func setMaximumPairs(_ pairs: Int)
    {
        setSettings(StreamDistanceMatrixSettings(strategy: strategyName, maximumPairs: Self.clampedMaximumPairs(pairs)))
    }

    override public var settingsSize: SettingsViewSize { .Small }

    override public func settingsView() -> AnyView
    {
        performOnMainSync { AnyView(StreamDistanceMatrixSettingsView(node: self, model: maximumPairsModel)) }
    }

    @MainActor
    @Observable final class MaximumPairsModel
    {
        var maximumPairs: Int
        {
            didSet
            {
                guard maximumPairs != node?.maximumPairs else { return }
                node?.setMaximumPairs(maximumPairs)
            }
        }
        private weak var node: StreamDistanceMatrixNode?

        /// The most elements measured in full at this many pairs.
        var elementCount: Int { StreamDistanceMatrixNode.elementCount(withinPairs: maximumPairs) }
        /// The GPU memory the three outputs take at this many pairs.
        var memoryByteCount: Int64 { Int64(maximumPairs) * Int64(StreamDistanceMatrixNode.bytesPerPair) }

        init(node: StreamDistanceMatrixNode)
        {
            self.node = node
            self.maximumPairs = node.maximumPairs
        }

        func refreshFromNode()
        {
            guard let node, maximumPairs != node.maximumPairs else { return }
            maximumPairs = node.maximumPairs
        }
    }

    /// Nil until a settings view asks for it.
    private var _maximumPairsModelStorage: MaximumPairsModel?

    var maximumPairsModel: MaximumPairsModel
    {
        performOnMainSync
        {
            if let model = _maximumPairsModelStorage { return model }
            let model = MaximumPairsModel(node: self)
            _maximumPairsModelStorage = model
            return model
        }
    }

    private struct DistanceMatrixUniforms
    {
        var capacity: UInt32
        var stride: UInt32
        var offset: UInt32
        var scalar: UInt32
        var components: UInt32
        var hasGPUCount: UInt32
        var metric: UInt32
        var reserved: UInt32 = 0
    }

    override public func rebuildPorts(forStrategy strategy: (any NodeStrategyOption)?)
    {
        super.rebuildPorts(forStrategy: strategy)
        guard let elementType = strategy as? PortType else { return }

        addOrReplaceDynamicPortPreservingIdentity(name: "inputStream", displayName: "Stream", portType: .Stream(elementType: elementType),
                                                  kind: .Inlet, description: "The elements to measure every pair of")
        let portOrder = ["inputStream", "inputMetric", "outputDistances", "outputFirst", "outputSecond"]
        let reordered: [Port] = portOrder.compactMap { name in let port: Port? = findPort(named: name); return port }
        if reordered.count == ports.count { reorderPorts(reordered) }

        let input: Port? = findPort(named: "inputStream")
        resolvedInput = input as? any GPUStreamPort
        kernelChanged = true
    }

    override public func enableExecution(renderer: GraphRenderer) throws
    {
        kernel.compile(source: Self.source, functionNames: ["streamDistanceMatrix", "streamDistanceMatrixCount"], device: context.device)
        kernelChanged = true
        invalidatePresentation()
        try super.enableExecution(renderer: renderer)
    }

    override public func disableExecution(renderer: GraphRenderer) throws
    {
        kernel.release()
        try super.disableExecution(renderer: renderer)
    }

    override public func deriveStatuses() -> [NodeStatus]
    {
        [kernel.failure.map { NodeStatus.error($0) }, executionStatus].compactMap { $0 }
    }

    private func setExecutionStatus(_ status: NodeStatus?)
    {
        guard status != executionStatus else { return }
        executionStatus = status
        invalidatePresentation()
    }

    private func clearOutputs()
    {
        outputDistances.send(nil)
        outputFirst.send(nil)
        outputSecond.send(nil)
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

        guard let input = resolvedInput?.currentStream else
        {
            setExecutionStatus(nil)
            clearOutputs()
            return
        }
        // Past Maximum Pairs, the first elements it allows are measured rather than none.
        let inputCapacity = input.count.capacity
        let capacity = min(inputCapacity, Self.elementCount(withinPairs: maximumPairs))
        let pairCapacity = capacity * max(capacity - 1, 0) / 2
        setExecutionStatus(capacity < inputCapacity
                           ? .warning("Measuring the first \(capacity) of \(inputCapacity) elements, the most Maximum Pairs (\(maximumPairs)) allows")
                           : nil)
        guard let pipelines = kernel.pipelines, pipelines.count == 2 else
        {
            clearOutputs()
            return
        }

        let allocator = context.gpuAllocator
        let length = max(pairCapacity, 1) * 4
        let distances = try allocator.makeBuffer(length: length, memoryClass: .gpuOnly, label: "Stream Distance Matrix Distances")
        let first = try allocator.makeBuffer(length: length, memoryClass: .gpuOnly, label: "Stream Distance Matrix First")
        let second = try allocator.makeBuffer(length: length, memoryClass: .gpuOnly, label: "Stream Distance Matrix Second")

        var pairCount = GPUStreamCount.known(pairCapacity)
        if capacity > 1
        {
            let layout = input.attribute.layout
            let metric: UInt32
            switch currentMetric(from: inputMetric)
            {
            case .euclidean: metric = 0
            case .manhattan: metric = 1
            case .cosine: metric = 2
            }
            var liveCount: PointsDrawArguments?
            var livePairs: PointsDrawArguments?
            if case let .gpu(arguments, _) = input.count
            {
                liveCount = arguments
                let record = try allocator.makeBuffer(length: PointsDrawArguments.recordLength, memoryClass: .gpuOnly,
                                                      label: "Stream Distance Matrix Count")
                livePairs = try PointsDrawArguments(buffer: record, offset: 0)
            }
            var uniforms = DistanceMatrixUniforms(capacity: UInt32(capacity), stride: UInt32(layout.byteStride), offset: UInt32(layout.byteOffset),
                                                  scalar: layout.scalar == .float16 ? 1 : 0, components: UInt32(layout.components),
                                                  hasGPUCount: liveCount == nil ? 0 : 1, metric: metric)
            guard let encoder = commandBuffer.makeComputeCommandEncoder() else
            {
                throw FabricError(.execution(.gpu), severity: .recoverable, message: "Unable to encode Stream Distance Matrix")
            }
            encoder.label = "Stream Distance Matrix"
            encoder.setComputePipelineState(pipelines[0])
            encoder.setBuffer(input.attribute.buffer, offset: 0, index: 0)
            encoder.setBuffer(distances, offset: 0, index: 1)
            encoder.setBuffer(first, offset: 0, index: 2)
            encoder.setBuffer(second, offset: 0, index: 3)
            encoder.setBytes(&uniforms, length: MemoryLayout<DistanceMatrixUniforms>.stride, index: 4)
            // Without a GPU count, the input stands in; the kernels never read it as one.
            encoder.setBuffer(liveCount?.buffer ?? input.attribute.buffer, offset: liveCount?.offset ?? 0, index: 5)
            // One thread per (i, j); only i < j measure.
            let side = min(pipelines[0].maxTotalThreadsPerThreadgroup, 256) >= 256 ? 16 : 8
            encoder.dispatchThreads(MTLSize(width: capacity, height: capacity, depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: side, height: side, depth: 1))
            if let livePairs
            {
                encoder.setComputePipelineState(pipelines[1])
                encoder.setBuffer(livePairs.buffer, offset: livePairs.offset, index: 6)
                encoder.dispatchThreads(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
                pairCount = .gpu(livePairs, capacity: pairCapacity)
            }
            encoder.endEncoding()
        }

        let floatLayout = AttributeLayout(scalar: .float32, components: 1, byteOffset: 0, byteStride: 4)
        let intLayout = AttributeLayout(scalar: .int32, components: 1, byteOffset: 0, byteStride: 4)
        outputDistances.send(try GPUStream(attribute: PublishedAttribute(adopting: distances, layout: floatLayout, count: pairCapacity), count: pairCount), force: true)
        outputFirst.send(try GPUStream(attribute: PublishedAttribute(adopting: first, layout: intLayout, count: pairCapacity), count: pairCount), force: true)
        outputSecond.send(try GPUStream(attribute: PublishedAttribute(adopting: second, layout: intLayout, count: pairCapacity), count: pairCount), force: true)
    }

    static let source = """
    #include <metal_stdlib>
    using namespace metal;

    struct DistanceMatrixUniforms {
        uint capacity;
        uint stride;
        uint offset;
        uint scalar;      // 0 float32, 1 float16
        uint components;
        uint hasGPUCount;
        uint metric;      // 0 Euclidean, 1 Manhattan, 2 Cosine
        uint reserved;
    };

    // An element as a float4, its missing components zero, which no metric counts.
    static float4 fabricElement(device const uchar *data, constant DistanceMatrixUniforms &u, uint index) {
        device const uchar *element = data + u.offset + index * u.stride;
        float4 value = float4(0.0);
        for (uint component = 0; component < min(u.components, 4u); component++) {
            value[component] = u.scalar == 1 ? float(((device const half *)element)[component]) : ((device const float *)element)[component];
        }
        return value;
    }

    // Pair (i, j), i < j, of `live` elements, written at its place in the upper triangle:
    // row i starts after the i rows before it, of live - 1, live - 2 … pairs.
    kernel void streamDistanceMatrix(device const uchar *data [[buffer(0)]],
                                     device float *distances [[buffer(1)]],
                                     device int *first [[buffer(2)]],
                                     device int *second [[buffer(3)]],
                                     constant DistanceMatrixUniforms &u [[buffer(4)]],
                                     device const uint *gpuCount [[buffer(5)]],
                                     uint2 position [[thread_position_in_grid]]) {
        const uint i = position.y;
        const uint j = position.x;
        const uint live = u.hasGPUCount != 0 ? min(gpuCount[0], u.capacity) : u.capacity;
        if (i >= j || j >= live) { return; }
        const uint pair = uint(ulong(i) * ulong(2 * live - i - 1) / 2) + (j - i - 1);
        const float4 a = fabricElement(data, u, i);
        const float4 b = fabricElement(data, u, j);
        float value;
        if (u.metric == 1) {
            value = dot(abs(a - b), float4(1.0));
        } else if (u.metric == 2) {
            const float lengths = length(a) * length(b);
            value = lengths > 0.0 ? 1.0 - dot(a, b) / lengths : 0.0;
        } else {
            value = distance(a, b);
        }
        distances[pair] = value;
        first[pair] = int(i);
        second[pair] = int(j);
    }

    // MTLDrawPrimitivesIndirectArguments: live × (live - 1) / 2 pairs, one instance, starting at 0.
    kernel void streamDistanceMatrixCount(constant DistanceMatrixUniforms &u [[buffer(4)]],
                                          device const uint *gpuCount [[buffer(5)]],
                                          device uint *pairs [[buffer(6)]],
                                          uint id [[thread_position_in_grid]]) {
        if (id != 0) { return; }
        const uint live = min(gpuCount[0], u.capacity);
        pairs[0] = live > 1 ? uint(ulong(live) * ulong(live - 1) / 2) : 0;
        pairs[1] = 1;
        pairs[2] = 0;
        pairs[3] = 0;
    }
    """
}

private struct StreamDistanceMatrixSettingsView: View
{
    let node: StreamDistanceMatrixNode
    @Bindable var model: StreamDistanceMatrixNode.MaximumPairsModel

    var body: some View
    {
        VStack(alignment: .leading)
        {
            StrategyPickerView(model: node.strategySettingsModel)

            LabeledContent("Maximum Pairs")
            {
                TextField("Maximum Pairs", value: $model.maximumPairs, format: .number)
                    .labelsHidden()
                    .controlSize(.small)
            }

            Text("Up to \(model.elementCount.formatted()) elements, \(model.memoryByteCount.formatted(.byteCount(style: .memory))) of GPU memory")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding()
    }
}
