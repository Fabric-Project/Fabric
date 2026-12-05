//
//  StreamSplitNode.swift
//  Fabric
//

import Foundation
import Metal
import Satin
import SwiftUI

let streamSplitMinimumStreamCount = 2
let streamSplitMaximumStreamCount = 16

/// How Stream Split shares a stream's elements between its outputs.
public enum StreamSplitMode: String, CaseIterable, Codable, Sendable
{
    /// Block Size elements to each stream in turn, round and round: block-cyclic.
    case roundRobin = "Round Robin"
    /// One equal block per stream, in order.
    case planar = "Planar"
}

/// The settings of a Stream Split: the element type, as the strategy, how it shares the elements,
/// and how many streams it makes.
public struct StreamSplitSettings: StrategySettings
{
    public var strategy: String
    public var mode: StreamSplitMode
    public var streamCount: Int

    public init(strategy: String, mode: StreamSplitMode, streamCount: Int)
    {
        self.strategy = strategy
        self.mode = mode
        self.streamCount = streamCount
    }
}

/// Splits one stream into several on the GPU. Round Robin deals Block Size elements to each stream
/// in turn, round and round; Planar cuts the stream into one equal block per stream. Every stream
/// gets the same count. Copies bytes, so it serves every stream type.
public final class StreamSplitNode: StrategyNode
{
    override public class var name: String { "Stream Split" }
    override public class var nodeType: Node.NodeType { .Streams }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String { "Splits one stream into several of the same count on the GPU, a count the GPU wrote included. Round Robin deals Block Size elements to the first stream, the next Block Size to the second, and so on, round and round: a Block Size of 1 deals elements in turn, as Stream Deinterleave does for two. Planar cuts the stream into one equal block per stream, in order. Elements that make no whole round, or no whole block, are left out, with a warning. Choose the element type, the mode and how many streams in Settings." }

    override public class var strategyOptions: [any NodeStrategyOption] { PortType.streamElementTypes }

    public var elementType: PortType { strategyOption(as: PortType.self) ?? .Float }

    public static let defaultMode = StreamSplitMode.roundRobin

    /// Changed by apply(_:), through setMode(_:) or setSettings(_:). Init and decode assign it
    /// directly, before StrategyNode's initializer rebuilds the ports from it.
    public private(set) var mode: StreamSplitMode = StreamSplitNode.defaultMode
    {
        didSet
        {
            guard oldValue != mode else { return }
            performOnMainAsync { [weak self] in self?._splitModelStorage?.refreshFromNode() }
        }
    }

    /// Changed by apply(_:), through setStreamCount(_:) or setSettings(_:). Init and decode assign
    /// it directly, before StrategyNode's initializer rebuilds the ports from it.
    public private(set) var streamCount: Int = streamSplitMinimumStreamCount
    {
        didSet
        {
            guard oldValue != streamCount else { return }
            performOnMainAsync { [weak self] in self?._splitModelStorage?.refreshFromNode() }
        }
    }

    private static let inputStreamPortName = "inputStream"
    private static let blockSizePortName = "inputBlockSize"
    static func outputPortName(_ index: Int) -> String { "outputStream\(index)" }

    private let kernel = ComputeKernel()
    private var kernelChanged = true
    private var executionStatus: NodeStatus?
    // Resolved when the ports change, so execution looks up nothing.
    private var resolvedInput: (any GPUStreamPort)?
    private var resolvedBlockSize: ParameterPort<Int>?
    private var resolvedOutputs: [any GPUStreamPort] = []

    private enum StreamSplitCodingKeys: String, CodingKey
    {
        case mode
        case streamCount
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

    public init(context: Context, mode: StreamSplitMode, streamCount: Int, initialStrategy: String)
    {
        self.mode = mode
        self.streamCount = Self.clampedStreamCount(streamCount)
        super.init(context: context, initialStrategy: initialStrategy)
    }

    public convenience init(context: Context, settings: StreamSplitSettings)
    {
        self.init(context: context, mode: settings.mode, streamCount: settings.streamCount, initialStrategy: settings.strategy)
    }

    public required init(from decoder: any Decoder) throws
    {
        // Decoded before super.init: StrategyNode.init(from:) rebuilds the ports, which must see the
        // saved stream count, or it removes the saved outputs and their connections with them.
        let container = try decoder.container(keyedBy: StreamSplitCodingKeys.self)
        let savedMode = try container.decodeIfPresent(String.self, forKey: .mode)
        mode = savedMode.flatMap(StreamSplitMode.init(rawValue:)) ?? Self.defaultMode
        streamCount = Self.clampedStreamCount(try container.decodeIfPresent(Int.self, forKey: .streamCount) ?? streamSplitMinimumStreamCount)
        try super.init(from: decoder)
    }

    override public var settings: (any NodeSettings)? { StreamSplitSettings(strategy: strategyName, mode: mode, streamCount: streamCount) }

    override public func apply(_ settings: any NodeSettings)
    {
        guard let settings = settings as? StreamSplitSettings else { return }
        mode = settings.mode
        streamCount = Self.clampedStreamCount(settings.streamCount)
        super.apply(settings)
    }

    /// Changes how the elements are shared and keeps the rest of the settings.
    public func setMode(_ mode: StreamSplitMode)
    {
        setSettings(StreamSplitSettings(strategy: strategyName, mode: mode, streamCount: streamCount))
    }

    /// Changes how many streams the node makes and keeps the rest of the settings.
    public func setStreamCount(_ count: Int)
    {
        setSettings(StreamSplitSettings(strategy: strategyName, mode: mode, streamCount: Self.clampedStreamCount(count)))
    }

    static func clampedStreamCount(_ count: Int) -> Int
    {
        max(streamSplitMinimumStreamCount, min(count, streamSplitMaximumStreamCount))
    }

    override public func rebuildPorts(forStrategy strategy: (any NodeStrategyOption)?)
    {
        super.rebuildPorts(forStrategy: strategy)
        guard let elementType = strategy as? PortType else { return }

        let streamType = PortType.Stream(elementType: elementType)
        addOrReplaceDynamicPortPreservingIdentity(name: Self.inputStreamPortName, displayName: "Stream", portType: streamType,
                                                  kind: .Inlet, description: "The elements to share between the streams")

        let existingBlockSize: Port? = findPort(named: Self.blockSizePortName)
        switch (mode, existingBlockSize)
        {
        case (.roundRobin, nil):
            addDynamicPort(ParameterPort(parameter: IntParameter("Block Size", 1, 1, Int(Int32.max), .inputfield,
                                                                 "How many elements each stream takes in turn: 1 deals them one at a time")),
                           name: Self.blockSizePortName)
        case (.planar, let port?):
            removePort(port)
        default:
            break
        }

        for index in 0..<streamCount
        {
            addOrReplaceDynamicPortPreservingIdentity(name: Self.outputPortName(index), displayName: "Stream \(index + 1)", portType: streamType,
                                                      kind: .Outlet, description: "Stream \(index + 1)'s share of the elements")
        }
        for index in streamCount..<streamSplitMaximumStreamCount
        {
            if let port: Port = findPort(named: Self.outputPortName(index)) { removePort(port) }
        }

        let portOrder = [Self.inputStreamPortName, Self.blockSizePortName] + (0..<streamCount).map(Self.outputPortName)
        let reordered: [Port] = portOrder.compactMap { name in let port: Port? = findPort(named: name); return port }
        if reordered.count == ports.count { reorderPorts(reordered) }

        let input: Port? = findPort(named: Self.inputStreamPortName)
        resolvedInput = input as? any GPUStreamPort
        resolvedBlockSize = findPort(named: Self.blockSizePortName)
        resolvedOutputs = (0..<streamCount).compactMap { index in
            let port: Port? = findPort(named: Self.outputPortName(index))
            return port as? any GPUStreamPort
        }
        kernelChanged = true
    }

    override public func enableExecution(renderer: GraphRenderer) throws
    {
        kernel.compile(source: StreamSplitKernel.source, functionNames: StreamSplitKernel.functionNames, device: context.device)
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

    override public func execute(renderer: GraphRenderer,
                                 executionInfo: GraphExecutionInfo,
                                 renderPassDescriptor: MTLRenderPassDescriptor,
                                 commandBuffer: MTLCommandBuffer) throws
    {
        let kernelJustChanged = kernelChanged
        kernelChanged = false
        let inputsChanged = ports.contains { $0.kind == .Inlet && $0.valueDidChange }
        guard kernelJustChanged || inputsChanged else { return }

        guard let input = resolvedInput?.currentStream,
              let pipelines = kernel.pipelines, pipelines.count == StreamSplitKernel.functionNames.count
        else
        {
            setExecutionStatus(nil)
            resolvedOutputs.forEach { $0.clearStream() }
            return
        }

        let blockSize: Int
        switch mode
        {
        case .roundRobin: blockSize = max(1, resolvedBlockSize?.value ?? 1)
        case .planar: blockSize = StreamSplitKernel.planarBlockSize
        }
        let leftOut = try StreamSplitKernel.encode(pipelines: pipelines, input: input, outputs: resolvedOutputs, blockSize: blockSize,
                                                   label: "Stream Split", commandBuffer: commandBuffer, allocator: context.gpuAllocator)
        guard let leftOut, leftOut > 0 else
        {
            setExecutionStatus(nil)
            return
        }
        switch mode
        {
        case .roundRobin: setExecutionStatus(.warning("Leaving out the last \(leftOut) elements, which make no whole round of \(streamCount) blocks of \(blockSize)"))
        case .planar: setExecutionStatus(.warning("Leaving out the last \(leftOut) elements, which don't divide evenly into \(streamCount) streams"))
        }
    }

    // MARK: - Settings

    override public var settingsSize: SettingsViewSize { .Small }

    override public func settingsView() -> AnyView
    {
        performOnMainSync { AnyView(StreamSplitSettingsView(node: self, model: splitModel)) }
    }

    @MainActor
    @Observable final class SplitModel
    {
        var mode: StreamSplitMode
        {
            didSet
            {
                guard mode != node?.mode else { return }
                node?.setMode(mode)
            }
        }
        var streamCount: Int
        {
            didSet
            {
                guard streamCount != node?.streamCount else { return }
                node?.setStreamCount(streamCount)
            }
        }
        private weak var node: StreamSplitNode?

        init(node: StreamSplitNode)
        {
            self.node = node
            self.mode = node.mode
            self.streamCount = node.streamCount
        }

        func refreshFromNode()
        {
            guard let node else { return }
            if mode != node.mode { mode = node.mode }
            if streamCount != node.streamCount { streamCount = node.streamCount }
        }
    }

    /// Nil until a settings view asks for it.
    private var _splitModelStorage: SplitModel?

    var splitModel: SplitModel
    {
        performOnMainSync
        {
            if let model = _splitModelStorage { return model }
            let model = SplitModel(node: self)
            _splitModelStorage = model
            return model
        }
    }
}

private struct StreamSplitSettingsView: View
{
    let node: StreamSplitNode
    @Bindable var model: StreamSplitNode.SplitModel

    var body: some View
    {
        VStack(alignment: .leading)
        {
            StrategyPickerView(model: node.strategySettingsModel)

            Picker("Mode", selection: $model.mode)
            {
                ForEach(StreamSplitMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .controlSize(.small)

            Stepper(value: $model.streamCount, in: streamSplitMinimumStreamCount...streamSplitMaximumStreamCount)
            {
                Text("Streams \(model.streamCount)")
            }
        }
        .padding()
    }
}
