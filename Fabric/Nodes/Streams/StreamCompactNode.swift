//
//  StreamCompactNode.swift
//  Fabric
//

import Foundation
import Metal
import Satin
import SwiftUI
import simd

/// Which elements Stream Compact keeps, by their Keep value.
public enum StreamCompactRule: String, CaseIterable, Sendable
{
    case aboveThreshold = "Above Threshold"
    case belowThreshold = "Below Threshold"

    var kernelIndex: UInt32 { self == .aboveThreshold ? 0 : 1 }
}

/// Kills particles: keeps the elements whose Keep value passes Threshold, packed together in their
/// order, and drops the rest, on the GPU. Every stream loses the same elements, so element i of each
/// still describes one particle. The count is written on the GPU, so it never waits on the CPU.
public final class StreamCompactNode: Node
{
    override public class var name: String { "Stream Compact" }
    override public class var nodeType: Node.NodeType { .Streams }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String { "Keeps the elements whose Keep value is above (or below) Threshold, packed together in order, and drops the rest from every stream, on the GPU. Wire age into Keep with Below Threshold at a lifetime to kill old particles. Unwired, Keep keeps everything. Choose the streams in Settings; the first one's count is the count." }

    override public class func registerPorts(context: Context) -> [(name: String, port: Port)]
    {
        super.registerPorts(context: context) + [
            ("inputKeep", NodePort<GPUStream<Float>>(name: "Keep", kind: .Inlet, description: "One value per element, tested against Threshold; a shorter stream repeats its last value")),
            ("inputThreshold", ParameterPort(parameter: FloatParameter("Threshold", 0.5, .inputfield, "The value Keep is tested against"))),
            ("inputRule", ParameterPort(parameter: StringParameter("Keep When", StreamCompactRule.aboveThreshold.rawValue,
                                                                   StreamCompactRule.allCases.map(\.rawValue), .dropdown,
                                                                   "Keep elements whose Keep is above Threshold, or below it"))),
        ]
    }

    public var inputKeep: NodePort<GPUStream<Float>> { port(named: "inputKeep") }
    public var inputThreshold: ParameterPort<Float> { port(named: "inputThreshold") }
    public var inputRule: ParameterPort<String> { port(named: "inputRule") }

    public var rule: StreamCompactRule
    {
        get { StreamCompactRule(rawValue: inputRule.value ?? "") ?? .aboveThreshold }
        set { inputRule.value = newValue.rawValue }
    }

    static let inputPrefix = "inputStream."
    static let outputPrefix = "outputStream."
    private static let functionNames = ["streamCompactFlags", "streamCompactScatter", "streamCompactScan", "streamCompactAddOffsets"]

    private(set) var listSettings: StreamListSettings
    private let kernel = ComputeKernel()
    /// The kernel or the streams changed, so the next execution runs whatever the inputs say.
    private var kernelChanged = true
    /// Binds a missing input with no elements, and backs an empty output.
    private lazy var placeholder: MTLBuffer? = context.device.makeBuffer(length: 16, options: .storageModeShared)
    private let emptyStreams = EmptyStreamCache()

    // Resolved when the settings change.
    private var resolvedInputs: [(any GPUStreamPort)?] = []
    private var resolvedOutputs: [StreamKernel.ResolvedOutput] = []
    // Scratch kept across executions.
    private var layoutScratch = ContiguousArray<StreamKernel.Layout>()
    private var outputBufferScratch = ContiguousArray<MTLBuffer>()

    public required init(context: Context)
    {
        self.listSettings = .particles
        super.init(context: context)
        rebuildStreamPorts()
    }

    public init(context: Context, settings: StreamListSettings)
    {
        self.listSettings = settings.normalized()
        super.init(context: context)
        rebuildStreamPorts()
    }

    public required init(from decoder: any Decoder) throws
    {
        self.listSettings = ((try? StreamListSettings(from: decoder)) ?? .particles).normalized()
        try super.init(from: decoder)
        rebuildStreamPorts()
    }

    override public var settings: (any NodeSettings)? { listSettings }

    override public func apply(_ settings: any NodeSettings)
    {
        guard let settings = settings as? StreamListSettings else { return }
        listSettings = settings.normalized()
        rebuildStreamPorts()
        if executionState != .disabled { compileKernel() }
        performOnMainAsync { [weak self] in self?._settingsModelStorage?.refreshFromNode() }
        super.apply(settings)
    }

    /// Keep, Threshold and Keep When, then the streams in and out.
    private func rebuildStreamPorts()
    {
        let streams = listSettings.streams
        StreamKernel.syncPorts(of: self, prefix: Self.inputPrefix, fields: streams, kind: .Inlet)
        StreamKernel.syncPorts(of: self, prefix: Self.outputPrefix, fields: streams, kind: .Outlet,
                               description: { "The kept elements of the \($0.name) stream" })

        let order = ["inputKeep", "inputThreshold", "inputRule"]
            + streams.map { Self.inputPrefix + $0.name + "." + $0.elementTypeName }
            + streams.map { Self.outputPrefix + $0.name + "." + $0.elementTypeName }
        let ordered: [Port] = order.compactMap { name in let port: Port? = findPort(named: name); return port }
        if ordered.count == ports.count { reorderPorts(ordered) }

        resolvedInputs = StreamList.resolve(of: self, prefix: Self.inputPrefix, streams: streams)
        resolvedOutputs = StreamList.resolveOutputs(of: self, streams: streams, label: "Stream Compact")
    }

    // MARK: Kernel

    private func compileKernel()
    {
        kernel.compile(source: Self.generatedSource(for: listSettings.streams), functionNames: Self.functionNames, device: context.device)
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
        kernel.release()
        try super.disableExecution(renderer: renderer)
    }

    override public func deriveStatuses() -> [NodeStatus] { kernel.failure.map { [NodeStatus.error($0)] } ?? [] }

    private struct Uniforms
    {
        var capacity: UInt32
        var rule: UInt32
        var threshold: Float
        var reserved: Float = 0
    }

    /// Three passes over the streams' capacity: flag each element kept, scan the flags into each kept
    /// element's place (1-based, inclusive), then copy each kept element to its place. The last
    /// element's scan is the count. Every pass binds the same buffers, so they're declared alike.
    static func generatedSource(for streams: [StreamKernelField]) -> String
    {
        let inputs = [StreamKernelField(name: "keep", elementType: .Float)] + StreamList.renamed(streams, prefix: "in_")
        let counted = streams[0].name
        let parameters = """
            constant StreamCompactUniforms &uniforms [[buffer(0)]],
            device uint *arguments [[buffer(1)]],
            device uint *places [[buffer(2)]],
        \(StreamList.outputParameters(streams, prefix: "out_", firstBuffer: 3))
        \(StreamKernel.inputParameters(inputs, firstBuffer: 3 + streams.count))
            uint id [[thread_position_in_grid]]
        """
        let copies = streams.map { field in
            "        out_\(field.name)[place] = \(StreamKernel.outputStorage(field.elementType).store("inputs.in_\(field.name).read(id)"));"
        }.joined(separator: "\n")

        return """
        #include <metal_stdlib>
        using namespace metal;

        \(StreamKernel.preamble)

        \(StreamKernel.inputsStruct(named: "StreamCompactInputs", fields: inputs))

        \(StreamList.writeCountHelper)

        struct StreamCompactUniforms {
            uint capacity;
            uint rule;
            float threshold;
            float reserved;
        };

        /// 1 for an element kept, 0 for one dropped or past the counted stream's count.
        kernel void streamCompactFlags(
        \(parameters)) {
        \(StreamKernel.inputsInitializer(structName: "StreamCompactInputs", fields: inputs))
            if (id >= uniforms.capacity) { return; }
            bool kept = id < inputs.in_\(counted).count();
            const uint keepCount = inputs.keep.count();
            if (kept && keepCount > 0) {
                const float keep = inputs.keep.read(min(id, keepCount - 1));
                kept = uniforms.rule == 0 ? keep > uniforms.threshold : keep < uniforms.threshold;
            }
            places[id] = kept ? 1u : 0u;
        }

        /// Copies each kept element to its place; the last thread writes the count.
        kernel void streamCompactScatter(
        \(parameters)) {
        \(StreamKernel.inputsInitializer(structName: "StreamCompactInputs", fields: inputs))
            if (id >= uniforms.capacity) { return; }
            const uint inclusive = places[id];
            const uint previous = id > 0 ? places[id - 1] : 0u;
            if (id == uniforms.capacity - 1) { fabricWriteCount(arguments, inclusive); }
            if (inclusive != previous) {
                const uint place = inclusive - 1;
        \(copies)
            }
        }

        \(scanSource)
        """
    }

    // MARK: Scan

    static let scanBlock = 1024

    /// Inclusive prefix sum of `count` uints, in place: per block of 1024, then the blocks' totals,
    /// scanned the same way, added back. As Points on Geometry scans its areas, in integers.
    private static let scanSource = """
    kernel void streamCompactScan(device uint *data [[buffer(0)]],
                                  device uint *sums [[buffer(1)]],
                                  constant uint &length [[buffer(2)]],
                                  uint group [[threadgroup_position_in_grid]],
                                  uint t [[thread_index_in_threadgroup]],
                                  uint lane [[thread_index_in_simdgroup]],
                                  uint simdGroup [[simdgroup_index_in_threadgroup]],
                                  uint simdWidth [[threads_per_simdgroup]]) {
        threadgroup uint simdTotals[32];
        const uint base = group * 1024 + t * 4;
        uint items[4];
        uint sum = 0;
        for (uint i = 0; i < 4; ++i) {
            items[i] = base + i < length ? data[base + i] : 0u;
            sum += items[i];
        }

        const uint prefix = simd_prefix_exclusive_sum(sum);
        if (lane == simdWidth - 1) { simdTotals[simdGroup] = prefix + sum; }
        threadgroup_barrier(mem_flags::mem_threadgroup);
        if (simdGroup == 0) {
            const uint groups = (256 + simdWidth - 1) / simdWidth;
            const uint total = lane < groups ? simdTotals[lane] : 0u;
            const uint offset = simd_prefix_exclusive_sum(total);
            if (lane < groups) { simdTotals[lane] = offset; }
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);

        uint running = simdTotals[simdGroup] + prefix;
        for (uint i = 0; i < 4; ++i) {
            running += items[i];
            if (base + i < length) { data[base + i] = running; }
        }
        if (t == 255) { sums[group] = running; }
    }

    kernel void streamCompactAddOffsets(device uint *data [[buffer(0)]],
                                        device const uint *sums [[buffer(1)]],
                                        constant uint &length [[buffer(2)]],
                                        uint group [[threadgroup_position_in_grid]],
                                        uint t [[thread_index_in_threadgroup]]) {
        if (group == 0) { return; }
        const uint offset = sums[group - 1];
        const uint base = group * 1024 + t * 4;
        for (uint i = 0; i < 4; ++i) {
            if (base + i < length) { data[base + i] += offset; }
        }
    }
    """

    /// The block totals for each level of a scan of `count` elements, allocated before the encoder
    /// opens so a failed allocation can't leave it open.
    private static func makeScanScratch(count: Int, allocator: GPUAllocator) throws -> [MTLBuffer]
    {
        var scratch: [MTLBuffer] = []
        var remaining = count
        repeat
        {
            let groups = (remaining + scanBlock - 1) / scanBlock
            scratch.append(try allocator.makeBuffer(length: max(groups, 1) * 4, memoryClass: .gpuOnly, label: "Stream Compact Scan"))
            remaining = groups
        } while remaining > 1
        return scratch
    }

    /// Scans `count` uints in `buffer` in place, with `scratch` from `makeScanScratch`. Binds buffers
    /// 0 to 2, which the caller rebinds after.
    private static func encodeInclusiveScan(_ buffer: MTLBuffer, count: Int, scratch: ArraySlice<MTLBuffer>,
                                            encoder: MTLComputeCommandEncoder,
                                            scan: MTLComputePipelineState, addOffsets: MTLComputePipelineState)
    {
        guard let sums = scratch.first else { return }
        let groups = (count + scanBlock - 1) / scanBlock
        var length = UInt32(count)
        let threadgroup = MTLSize(width: 256, height: 1, depth: 1)

        encoder.setComputePipelineState(scan)
        encoder.setBuffer(buffer, offset: 0, index: 0)
        encoder.setBuffer(sums, offset: 0, index: 1)
        encoder.setBytes(&length, length: 4, index: 2)
        encoder.dispatchThreadgroups(MTLSize(width: groups, height: 1, depth: 1), threadsPerThreadgroup: threadgroup)

        guard groups > 1 else { return }
        encodeInclusiveScan(sums, count: groups, scratch: scratch.dropFirst(), encoder: encoder, scan: scan, addOffsets: addOffsets)

        encoder.setComputePipelineState(addOffsets)
        encoder.setBuffer(buffer, offset: 0, index: 0)
        encoder.setBuffer(sums, offset: 0, index: 1)
        encoder.setBytes(&length, length: 4, index: 2)
        encoder.dispatchThreadgroups(MTLSize(width: groups, height: 1, depth: 1), threadsPerThreadgroup: threadgroup)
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
        guard kernelJustChanged || inputsChanged else { return }

        guard let pipelines = kernel.pipelines, pipelines.count == Self.functionNames.count, let placeholder,
              let counted = resolvedInputs.first??.currentStream
        else
        {
            for output in resolvedOutputs { output.port?.clearStream() }
            return
        }

        let capacity = counted.count.capacity
        guard capacity > 0 else
        {
            for output in resolvedOutputs { try emptyStreams.send(to: output, placeholder: placeholder) }
            return
        }

        let allocator = context.gpuAllocator
        let countBuffer = try StreamList.makeCountBuffer(allocator: allocator, label: "Stream Compact Count")
        let places = try allocator.makeBuffer(length: capacity * 4, memoryClass: .gpuOnly, label: "Stream Compact Places")
        outputBufferScratch.removeAll(keepingCapacity: true)
        for output in resolvedOutputs
        {
            outputBufferScratch.append(try allocator.makeBuffer(length: capacity * output.storage.byteStride, memoryClass: .gpuOnly, label: output.label))
        }

        let scanScratch = try Self.makeScanScratch(count: capacity, allocator: allocator)

        // Fresh buffers hold nothing until the kernels run, so with no encoder nothing is published.
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else
        {
            throw FabricError(.execution(.gpu), severity: .recoverable, message: "Unable to encode Stream Compact")
        }
        var uniforms = Uniforms(capacity: UInt32(capacity), rule: rule.kernelIndex, threshold: inputThreshold.value ?? 0.5)
        encoder.label = "Stream Compact"

        // Binds what the flag and scatter passes read; the scan rebinds 0 to 2, so this runs again after it.
        func bindPassBuffers()
        {
            encoder.setBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
            encoder.setBuffer(countBuffer, offset: 0, index: 1)
            encoder.setBuffer(places, offset: 0, index: 2)
        }

        bindPassBuffers()
        for (index, buffer) in outputBufferScratch.enumerated()
        {
            encoder.setBuffer(buffer, offset: 0, index: 3 + index)
        }
        var inputs: [(any GPUStreamPort)?] = [inputKeep]
        inputs.append(contentsOf: resolvedInputs)
        StreamKernel.bind(inputs, encoder: encoder, firstBuffer: 3 + resolvedOutputs.count, placeholder: placeholder, layouts: &layoutScratch)

        BaseGPUPointsNode.dispatchPerPoint(encoder, pipeline: pipelines[0], count: capacity)
        Self.encodeInclusiveScan(places, count: capacity, scratch: scanScratch[...], encoder: encoder, scan: pipelines[2], addOffsets: pipelines[3])
        bindPassBuffers()
        BaseGPUPointsNode.dispatchPerPoint(encoder, pipeline: pipelines[1], count: capacity)
        encoder.endEncoding()

        let count = GPUStreamCount.gpu(try PointsDrawArguments(buffer: countBuffer, offset: 0), capacity: capacity)
        for (output, buffer) in zip(resolvedOutputs, outputBufferScratch)
        {
            try output.port?.sendStream(attribute: PublishedAttribute(adopting: buffer, layout: output.layout, count: capacity), count: count)
        }
    }

    // MARK: Settings View

    /// Nil until a settings view asks for it.
    private var _settingsModelStorage: StreamListSettingsModel?

    var settingsModel: StreamListSettingsModel
    {
        performOnMainSync
        {
            if let model = _settingsModelStorage { return model }
            let model = StreamListSettingsModel(current: { [weak self] in self?.listSettings.streams ?? [] },
                                                apply: { [weak self] in self?.setSettings($0) })
            _settingsModelStorage = model
            return model
        }
    }

    override public func providesSettingsView() -> Bool { true }

    override public func settingsView() -> AnyView
    {
        performOnMainSync
        {
            AnyView(StreamListSettingsView(model: settingsModel,
                                           guidance: "Each stream is one value per particle, with an inlet and an outlet. Every stream drops the same elements, so element i of each still describes one particle."))
        }
    }

    override public var settingsSize: SettingsViewSize
    {
        .Custom(size: CGSize(width: 420, height: 320))
    }
}
