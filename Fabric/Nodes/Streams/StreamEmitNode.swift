//
//  StreamEmitNode.swift
//  Fabric
//

import Foundation
import Metal
import Satin
import SwiftUI
import simd

/// Births particles: appends the New streams after the current ones on the GPU, up to Maximum
/// Count. Wire Stream Feedback's particles into the streams and freshly spawned ones, such as
/// Stream Random with Every Frame or Points on Geometry, into New. The count is written on the
/// GPU, so a count that changes every frame never waits on the CPU.
public final class StreamEmitNode: Node
{
    override public class var name: String { "Stream Emit" }
    override public class var nodeType: Node.NodeType { .Streams }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String { "Appends the New streams after the current ones on the GPU, up to Maximum Count; past it, the newest are dropped. Wire Stream Feedback's particles into the streams and new ones into New, for a particle emitter. Choose the streams in Settings; the first one's counts are the counts." }

    override public class func registerPorts(context: Context) -> [(name: String, port: Port)]
    {
        super.registerPorts(context: context) + [
            ("inputMaximum", ParameterPort(parameter: IntParameter("Maximum Count", 100_000, .inputfield, "The most elements the streams hold; new ones past it are dropped"))),
        ]
    }

    public var inputMaximum: ParameterPort<Int> { port(named: "inputMaximum") }

    static let currentPrefix = "inputStream."
    static let newPrefix = "inputNew."
    static let outputPrefix = "outputStream."

    private(set) var listSettings: StreamListSettings
    private let kernel = ComputeKernel()
    /// The kernel or the streams changed, so the next execution runs whatever the inputs say.
    private var kernelChanged = true
    /// Binds a missing input with no elements, and backs an empty output.
    private lazy var placeholder: MTLBuffer? = context.device.makeBuffer(length: 16, options: .storageModeShared)
    private let emptyStreams = EmptyStreamCache()

    // Resolved when the settings change.
    private var resolvedCurrent: [(any GPUStreamPort)?] = []
    private var resolvedNew: [(any GPUStreamPort)?] = []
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

    /// Maximum Count, then the current streams, the new ones, and the outputs.
    private func rebuildStreamPorts()
    {
        let streams = listSettings.streams
        StreamKernel.syncPorts(of: self, prefix: Self.currentPrefix, fields: streams, kind: .Inlet,
                               description: { "The current \($0.name) stream: last frame's particles" })
        StreamKernel.syncPorts(of: self, prefix: Self.newPrefix, fields: streams, kind: .Inlet, displayPrefix: "New ",
                               description: { "The \($0.name) stream of the particles to add" })
        StreamKernel.syncPorts(of: self, prefix: Self.outputPrefix, fields: streams, kind: .Outlet,
                               description: { "The current \($0.name) stream, then the new one" })

        let order = ["inputMaximum"]
            + streams.map { Self.currentPrefix + $0.name + "." + $0.elementTypeName }
            + streams.map { Self.newPrefix + $0.name + "." + $0.elementTypeName }
            + streams.map { Self.outputPrefix + $0.name + "." + $0.elementTypeName }
        let ordered: [Port] = order.compactMap { name in let port: Port? = findPort(named: name); return port }
        if ordered.count == ports.count { reorderPorts(ordered) }

        resolvedCurrent = StreamList.resolve(of: self, prefix: Self.currentPrefix, streams: streams)
        resolvedNew = StreamList.resolve(of: self, prefix: Self.newPrefix, streams: streams)
        resolvedOutputs = StreamList.resolveOutputs(of: self, streams: streams, label: "Stream Emit")
    }

    // MARK: Kernel

    private func compileKernel()
    {
        kernel.compile(source: Self.generatedSource(for: listSettings.streams), functionNames: ["streamEmitKernel"], device: context.device)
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
        var reserved0: UInt32 = 0
        var reserved1: UInt32 = 0
        var reserved2: UInt32 = 0
    }

    /// One thread per output element: the current element while there is one, then the new one,
    /// up to the capacity, which Maximum Count bounds. Thread 0 writes the count.
    static func generatedSource(for streams: [StreamKernelField]) -> String
    {
        let current = StreamList.renamed(streams, prefix: "current_")
        let new = StreamList.renamed(streams, prefix: "new_")
        let inputs = current + new
        let counted = streams[0].name
        let copies = streams.map { field in
            let value = "(fromCurrent ? \(StreamKernel.metalType(field.elementType))(inputs.current_\(field.name).read(source)) : \(StreamKernel.metalType(field.elementType))(inputs.new_\(field.name).read(source)))"
            return "    out_\(field.name)[id] = \(StreamKernel.outputStorage(field.elementType).store(value));"
        }.joined(separator: "\n")

        return """
        #include <metal_stdlib>
        using namespace metal;

        \(StreamKernel.preamble)

        \(StreamKernel.inputsStruct(named: "StreamEmitInputs", fields: inputs))

        \(StreamList.writeCountHelper)

        struct StreamEmitUniforms {
            uint capacity;
            uint reserved0;
            uint reserved1;
            uint reserved2;
        };

        kernel void streamEmitKernel(constant StreamEmitUniforms &uniforms [[buffer(0)]],
            device uint *arguments [[buffer(1)]],
        \(StreamList.outputParameters(streams, prefix: "out_", firstBuffer: 2))
        \(StreamKernel.inputParameters(inputs, firstBuffer: 2 + streams.count))
            uint id [[thread_position_in_grid]]) {
        \(StreamKernel.inputsInitializer(structName: "StreamEmitInputs", fields: inputs))
            if (id >= uniforms.capacity) { return; }
            const uint currentCount = inputs.current_\(counted).count();
            const uint newCount = inputs.new_\(counted).count();
            const uint total = min(currentCount + newCount, uniforms.capacity);
            if (id == 0) { fabricWriteCount(arguments, total); }
            if (id >= total) { return; }
            const bool fromCurrent = id < currentCount;
            const uint source = fromCurrent ? id : id - currentCount;
        \(copies)
        }
        """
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

        let current = resolvedCurrent.first??.currentStream
        let new = resolvedNew.first??.currentStream
        guard let pipeline = kernel.pipelines?.first, let placeholder, current != nil || new != nil else
        {
            for output in resolvedOutputs { output.port?.clearStream() }
            return
        }

        let maximum = max(inputMaximum.value ?? 0, 0)
        let capacity = min((current?.count.capacity ?? 0) + (new?.count.capacity ?? 0), maximum, Int(UInt32.max))
        guard capacity > 0 else
        {
            for output in resolvedOutputs { try emptyStreams.send(to: output, placeholder: placeholder) }
            return
        }

        let allocator = context.gpuAllocator
        let countBuffer = try StreamList.makeCountBuffer(allocator: allocator, label: "Stream Emit Count")
        outputBufferScratch.removeAll(keepingCapacity: true)
        for output in resolvedOutputs
        {
            outputBufferScratch.append(try allocator.makeBuffer(length: capacity * output.storage.byteStride, memoryClass: .gpuOnly, label: output.label))
        }

        // Fresh buffers hold nothing until the kernel runs, so with no encoder nothing is published.
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else
        {
            throw FabricError(.execution(.gpu), severity: .recoverable, message: "Unable to encode Stream Emit")
        }
        var uniforms = Uniforms(capacity: UInt32(capacity))
        encoder.label = "Stream Emit"
        encoder.setComputePipelineState(pipeline)
        encoder.setBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
        encoder.setBuffer(countBuffer, offset: 0, index: 1)
        for (index, buffer) in outputBufferScratch.enumerated()
        {
            encoder.setBuffer(buffer, offset: 0, index: 2 + index)
        }
        StreamKernel.bind(resolvedCurrent + resolvedNew, encoder: encoder, firstBuffer: 2 + resolvedOutputs.count,
                          placeholder: placeholder, layouts: &layoutScratch)
        BaseGPUPointsNode.dispatchPerPoint(encoder, pipeline: pipeline, count: capacity)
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
                                           guidance: "Each stream is one value per particle: a current inlet, a New inlet and an outlet. Element i of every stream is one particle."))
        }
    }

    override public var settingsSize: SettingsViewSize
    {
        .Custom(size: CGSize(width: 420, height: 320))
    }
}
