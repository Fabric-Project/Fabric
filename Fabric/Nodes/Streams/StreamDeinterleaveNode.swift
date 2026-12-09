//
//  StreamDeinterleaveNode.swift
//  Fabric
//

import Foundation
import Metal
import Satin

/// Undoes Stream Interleave on the GPU: the stream's even elements to A, its odd elements to B,
/// half its count each. Copies bytes, so it serves every stream type.
public final class StreamDeinterleaveNode: StrategyNode
{
    override public class var name: String { "Stream Deinterleave" }
    override public class var nodeType: Node.NodeType { .Streams }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String { "Undoes Stream Interleave on the GPU, dealing a stream's elements in turn to two streams: the first to A, the second to B, the third to A, and so on, half the count each, a count the GPU wrote included. Line starts and ends drawn as pairs become a stream of starts and a stream of ends. An odd last element has no partner and is left out. For more streams, or blocks of elements, use Stream Split. Choose the element type in Settings." }

    override public class var strategyOptions: [any NodeStrategyOption] { PortType.streamElementTypes }

    public var elementType: PortType { strategyOption(as: PortType.self) ?? .Float }

    private let kernel = ComputeKernel()
    private var kernelChanged = true
    private lazy var placeholder: MTLBuffer? = context.device.makeBuffer(length: 16, options: .storageModeShared)
    private let emptyStreams = EmptyStreamCache()
    private var executionStatus: NodeStatus?
    // Resolved when the element type changes, so execution looks up nothing.
    private var resolvedInput: (any GPUStreamPort)?
    private var resolvedOutputs: [any GPUStreamPort] = []

    override public func rebuildPorts(forStrategy strategy: (any NodeStrategyOption)?)
    {
        super.rebuildPorts(forStrategy: strategy)
        guard let elementType = strategy as? PortType else { return }

        let streamType = PortType.Stream(elementType: elementType)
        addOrReplaceDynamicPortPreservingIdentity(name: "inputStream", displayName: "Stream", portType: streamType,
                                                  kind: .Inlet, description: "The elements to deal in turn to A and B")
        addOrReplaceDynamicPortPreservingIdentity(name: "outputA", displayName: "A", portType: streamType,
                                                  kind: .Outlet, description: "The first element of each pair, such as line starts")
        addOrReplaceDynamicPortPreservingIdentity(name: "outputB", displayName: "B", portType: streamType,
                                                  kind: .Outlet, description: "The second element of each pair, such as line ends")
        let portOrder = ["inputStream", "outputA", "outputB"]
        let reordered: [Port] = portOrder.compactMap { name in let port: Port? = findPort(named: name); return port }
        if reordered.count == ports.count { reorderPorts(reordered) }

        let input: Port? = findPort(named: "inputStream")
        resolvedInput = input as? any GPUStreamPort
        resolvedOutputs = ["outputA", "outputB"].compactMap { name in
            let port: Port? = findPort(named: name)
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
              let pipelines = kernel.pipelines, pipelines.count == StreamSplitKernel.functionNames.count, let placeholder
        else
        {
            setExecutionStatus(nil)
            resolvedOutputs.forEach { $0.clearStream() }
            return
        }

        let leftOut = try StreamSplitKernel.encode(pipelines: pipelines, input: input, outputs: resolvedOutputs, blockSize: 1,
                                                   label: "Stream Deinterleave",
                                                   emptyStreams: emptyStreams, placeholder: placeholder, commandBuffer: commandBuffer, allocator: context.gpuAllocator)
        setExecutionStatus(leftOut.map { $0 > 0 } == true ? .warning("The last element has no partner and is left out") : nil)
    }
}
