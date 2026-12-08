//
//  StreamGatherNode.swift
//  Fabric
//

import Foundation
import Metal
import Satin
import simd

/// Gathers a stream's elements by an Index Stream on the GPU: each output element is the value the
/// index at its place names. Sorts, shuffles, reverses, repeats or picks out elements, by the
/// indices Stream Sort, Stream Index or Stream Compute make.
public final class StreamGatherNode: StrategyNode
{
    override public class var name: String { "Stream Gather" }
    override public class var nodeType: Node.NodeType { .Streams }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String { "Makes a stream on the GPU whose elements are Values' elements at the places Indices names, with the indices' count: sort a stream by Stream Sort's indices, shuffle it by random ones, reverse, repeat or pick out elements. An index that names no element, -1 included, gives zero. Choose the element type in Settings." }

    override public class var strategyOptions: [any NodeStrategyOption] { PortType.streamElementTypes }

    override public class func registerPorts(context: Context) -> [(name: String, port: Port)]
    {
        super.registerPorts(context: context) + [
            ("inputIndices", NodePort<GPUStream<Int>>(name: "Indices", kind: .Inlet, description: "The place in Values each element comes from")),
        ]
    }

    public var inputIndices: NodePort<GPUStream<Int>> { port(named: "inputIndices") }

    public var elementType: PortType { strategyOption(as: PortType.self) ?? .Float }

    private let kernel = ComputeKernel()
    private var kernelChanged = true
    private lazy var placeholder: MTLBuffer? = context.device.makeBuffer(length: 16, options: .storageModeShared)
    private let emptyStreams = EmptyStreamCache()
    // Resolved when the element type changes, so execution looks up nothing.
    private var resolvedValues: (any GPUStreamPort)?
    private var resolvedOutput: (any GPUStreamPort)?

    override public func rebuildPorts(forStrategy strategy: (any NodeStrategyOption)?)
    {
        super.rebuildPorts(forStrategy: strategy)
        guard let elementType = strategy as? PortType else { return }

        let streamType = PortType.Stream(elementType: elementType)
        addOrReplaceDynamicPortPreservingIdentity(name: "inputValues", displayName: "Values", portType: streamType,
                                                  kind: .Inlet, description: "The elements to gather from")
        addOrReplaceDynamicPortPreservingIdentity(name: "outputStream", displayName: "Gathered", portType: streamType,
                                                  kind: .Outlet, description: "One element per index")
        let portOrder = ["inputValues", "inputIndices", "outputStream"]
        let reordered: [Port] = portOrder.compactMap { name in let port: Port? = findPort(named: name); return port }
        if reordered.count == ports.count { reorderPorts(reordered) }

        let values: Port? = findPort(named: "inputValues")
        resolvedValues = values as? any GPUStreamPort
        let output: Port? = findPort(named: "outputStream")
        resolvedOutput = output as? any GPUStreamPort
        kernelChanged = true
    }

    override public func enableExecution(renderer: GraphRenderer) throws
    {
        kernel.compile(source: StreamGatherKernel.source, functionNames: StreamGatherKernel.functionNames, device: context.device)
        kernelChanged = true
        invalidatePresentation()
        try super.enableExecution(renderer: renderer)
    }

    override public func disableExecution(renderer: GraphRenderer) throws
    {
        kernel.release()
        try super.disableExecution(renderer: renderer)
    }

    override public func deriveStatuses() -> [NodeStatus] { kernel.failure.map { [NodeStatus.error($0)] } ?? [] }

    override public func execute(renderer: GraphRenderer,
                                 executionInfo: GraphExecutionInfo,
                                 renderPassDescriptor: MTLRenderPassDescriptor,
                                 commandBuffer: MTLCommandBuffer) throws
    {
        let kernelJustChanged = kernelChanged
        kernelChanged = false
        let inputsChanged = ports.contains { $0.kind == .Inlet && $0.valueDidChange }
        guard kernelJustChanged || inputsChanged, let output = resolvedOutput else { return }

        guard let values = resolvedValues?.currentStream, let indices = inputIndices.value, let pipeline = kernel.pipelines?.first, let placeholder else
        {
            output.clearStream()
            return
        }
        try StreamGatherKernel.encode(pipeline: pipeline, input: values, indices: indices, mode: .indices, offset: 0, count: indices.count,
                                      output: output, label: "Stream Gather",
                                      emptyStreams: emptyStreams, placeholder: placeholder, commandBuffer: commandBuffer, allocator: context.gpuAllocator)
    }
}
