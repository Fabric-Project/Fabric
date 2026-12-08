//
//  StreamCompactNode.swift
//  Fabric
//

import Foundation
import Metal
import Satin
import SwiftUI
import simd

/// Kills particles: keeps the elements whose Keep is true, packed together in their order, and drops the rest, on the GPU. Every stream loses the same elements, so element i of each
/// still describes one particle. The count is written on the GPU, so it never waits on the CPU.
public final class StreamCompactNode: Node
{
    override public class var name: String { "Stream Compact" }
    override public class var nodeType: Node.NodeType { .Streams }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String { "Keeps the elements whose Keep is true, packed together in order, and drops the rest from every stream, on the GPU. To kill old particles, wire age through Stream Compare, Less Than a lifetime, into Keep. Unwired, Keep keeps everything. Choose the streams in Settings. Keep and every stream are read together: the longest sets the count, and a shorter one repeats its last element, so a one-element one applies to every element." }

    override public class func registerPorts(context: Context) -> [(name: String, port: Port)]
    {
        super.registerPorts(context: context) + [
            ("inputKeep", NodePort<GPUStream<Bool>>(name: "Keep", kind: .Inlet, description: "Whether to keep each element; a shorter Keep repeats its last element")),
        ]
    }

    public var inputKeep: NodePort<GPUStream<Bool>> { port(named: "inputKeep") }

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

    /// Keep, then the streams in and out.
    private func rebuildStreamPorts()
    {
        let streams = listSettings.streams
        StreamKernel.syncPorts(of: self, prefix: Self.inputPrefix, fields: streams, kind: .Inlet)
        StreamKernel.syncPorts(of: self, prefix: Self.outputPrefix, fields: streams, kind: .Outlet,
                               description: { "The kept elements of the \($0.name) stream" })

        let order = ["inputKeep"]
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

    /// Why the last execution sent nothing, other than a kernel that didn't compile.
    private var executionStatus: NodeStatus?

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

    private struct Uniforms
    {
        var capacity: UInt32
        var reserved0: UInt32 = 0
        var reserved1: UInt32 = 0
        var reserved2: UInt32 = 0
    }

    /// Three passes over the streams' capacity: flag each element kept, scan the flags into each kept
    /// element's place (1-based, inclusive), then copy each kept element to its place. The last
    /// element's scan is the count. Every pass binds the same buffers, so they're declared alike.
    static func generatedSource(for streams: [StreamKernelField]) -> String
    {
        let inputs = [StreamKernelField(name: "keep", elementType: .Bool)] + StreamList.renamed(streams, prefix: "in_")
        let ruleAdds = inputs.map { "    rule.add(inputs.\($0.name).stream);" }.joined(separator: "\n")
        let parameters = """
            constant StreamCompactUniforms &uniforms [[buffer(0)]],
            device uint *arguments [[buffer(1)]],
            device uint *places [[buffer(2)]],
        \(StreamList.outputParameters(streams, prefix: "out_", firstBuffer: 3))
        \(StreamKernel.inputParameters(inputs, firstBuffer: 3 + streams.count))
            uint id [[thread_position_in_grid]]
        """
        let copies = streams.map { field in
            "        out_\(field.name)[place] = \(StreamKernel.outputStorage(field.elementType).store("fabricRepeatLast(inputs.in_\(field.name), id)"));"
        }.joined(separator: "\n")

        return """
        #include <metal_stdlib>
        using namespace metal;

        \(StreamKernel.preamble)

        \(StreamKernel.inputsStruct(named: "StreamCompactInputs", fields: inputs))


        struct StreamCompactUniforms {
            uint capacity;
            uint reserved0;
            uint reserved1;
            uint reserved2;
        };

        /// 1 for an element kept, 0 for one dropped or past the count Keep and the streams give by FabricCountRule.
        kernel void streamCompactFlags(
        \(parameters)) {
        \(StreamKernel.inputsInitializer(structName: "StreamCompactInputs", fields: inputs))
            if (id >= uniforms.capacity) { return; }
            FabricCountRule rule;
        \(ruleAdds)
            bool kept = id < rule.result();
            const uint keepCount = inputs.keep.count();
            if (kept && keepCount > 0) {
                kept = inputs.keep.read(min(id, keepCount - 1));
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

        \(StreamScan.source(type: "uint", scanName: "streamCompactScan", addOffsetsName: "streamCompactAddOffsets"))
        """
    }

    /// Keep at index 0, then each stream by its name, as the count rule numbers them.
    private func inputName(at index: Int) -> String
    {
        index == 0 ? "Keep" : listSettings.streams[index - 1].name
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

        // Keep and every stream are read together, by the one count rule.
        let combined = GPUStreamCount.combined([inputKeep.value?.count] + resolvedInputs.map { $0?.currentStream?.count })
        setExecutionStatus(combined?.difference.map {
            .warning($0.warning(shorterName: inputName(at: $0.shorter), longerName: inputName(at: $0.longer)))
        })
        guard let pipelines = kernel.pipelines, pipelines.count == Self.functionNames.count, let placeholder,
              resolvedInputs.contains(where: { $0?.currentStream != nil }), let combined
        else
        {
            for output in resolvedOutputs { output.port?.clearStream() }
            return
        }

        let capacity = combined.capacity
        guard capacity > 0 else
        {
            for output in resolvedOutputs { try emptyStreams.send(layout: output.layout, to: output.port, placeholder: placeholder) }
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

        let scanScratch = try StreamScan.makeScratch(count: capacity, stride: 4, allocator: allocator, label: "Stream Compact Scan")

        // Fresh buffers hold nothing until the kernels run, so with no encoder nothing is published.
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else
        {
            throw FabricError(.execution(.gpu), severity: .recoverable, message: "Unable to encode Stream Compact")
        }
        var uniforms = Uniforms(capacity: UInt32(capacity))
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
        StreamKernel.bind(streams: inputs.map { $0?.currentStream }, encoder: encoder, firstBuffer: 3 + resolvedOutputs.count, placeholder: placeholder, layouts: &layoutScratch)

        BaseGPUPointsNode.dispatchPerPoint(encoder, pipeline: pipelines[0], count: capacity)
        StreamScan.encodeInclusive(places, count: capacity, scratch: scanScratch[...], encoder: encoder, scan: pipelines[2], addOffsets: pipelines[3])
        bindPassBuffers()
        BaseGPUPointsNode.dispatchPerPoint(encoder, pipeline: pipelines[1], count: capacity)
        encoder.endEncoding()

        let count = GPUStreamCount.gpu(try DrawArguments(buffer: countBuffer, offset: 0), capacity: capacity)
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
