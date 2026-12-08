//
//  StreamVectorDecomposeNode.swift
//  Fabric
//

import Foundation
import Metal
import Satin
import simd

/// Takes a Vector 2, 3 or 4 stream apart on the GPU into one Float stream per component, each with
/// the vectors' count.
public final class StreamVectorDecomposeNode: StrategyNode
{
    override public class var name: String { "Stream Vector Decompose" }
    override public class var nodeType: Node.NodeType { .Streams }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String { "Takes a vector stream apart on the GPU into one Float stream per component, X and Y, then Z and W as the vector type in Settings adds them, each with the vectors' count. Inverse of Stream Vector Compose." }

    override public class var strategyOptions: [any NodeStrategyOption] { [PortType.Vector2, PortType.Vector3, PortType.Vector4] }

    public var elementType: PortType { strategyOption(as: PortType.self) ?? .Vector2 }

    /// One kernel per component, as each writes its own stream.
    private let componentKernels = (0 ..< 4).map { _ in StreamOperationKernel() }
    private var kernelsChanged = true

    // Resolved when the vector type changes, so execution looks up nothing.
    private var resolvedInput: (any GPUStreamPort)?
    private var resolvedOutputs: [(any GPUStreamPort)?] = []

    private struct DecomposeVectorUniforms
    {
        var count: UInt32
        var reserved0: UInt32 = 0
        var reserved1: UInt32 = 0
        var reserved2: UInt32 = 0
    }

    override public func rebuildPorts(forStrategy strategy: (any NodeStrategyOption)?)
    {
        super.rebuildPorts(forStrategy: strategy)
        guard let elementType = strategy as? PortType else { return }

        addOrReplaceDynamicPortPreservingIdentity(name: "inputStream", displayName: "Vectors", portType: .Stream(elementType: elementType),
                                                  kind: .Inlet, description: "The vectors to take apart")
        let components = StreamVectorComposeNode.componentCount(of: elementType)
        for (index, component) in StreamVectorComposeNode.componentNames.enumerated()
        {
            let portName = "output" + component
            if index < components
            {
                addOrReplaceDynamicPortPreservingIdentity(name: portName, displayName: component, portType: .Stream(elementType: .Float),
                                                          kind: .Outlet, description: "Each vector's \(component.lowercased())")
            }
            else if let unused: Port = findPort(named: portName)
            {
                removePort(unused)
            }
        }

        let outputNames = StreamVectorComposeNode.componentNames.prefix(components).map { "output" + $0 }
        let reordered: [Port] = (["inputStream"] + outputNames).compactMap { name in let port: Port? = findPort(named: name); return port }
        if reordered.count == ports.count { reorderPorts(reordered) }

        let input: Port? = findPort(named: "inputStream")
        resolvedInput = input as? any GPUStreamPort
        resolvedOutputs = outputNames.map { name in let port: Port? = findPort(named: name); return port as? any GPUStreamPort }
        if executionState != .disabled { compileKernels() }
    }

    private func compileKernels()
    {
        for (index, kernel) in componentKernels.enumerated() where index < resolvedOutputs.count
        {
            kernel.compile(source: Self.kernelSource(for: elementType, component: index), device: context.device)
        }
        kernelsChanged = true
        invalidatePresentation()
    }

    override public func enableExecution(renderer: GraphRenderer) throws
    {
        compileKernels()
        try super.enableExecution(renderer: renderer)
    }

    override public func disableExecution(renderer: GraphRenderer) throws
    {
        for kernel in componentKernels { kernel.release() }
        try super.disableExecution(renderer: renderer)
    }

    override public func deriveStatuses() -> [NodeStatus]
    {
        componentKernels.prefix(resolvedOutputs.count).compactMap(\.failure).prefix(1).map { NodeStatus.error($0) }
    }

    override public func execute(renderer: GraphRenderer,
                                 executionInfo: GraphExecutionInfo,
                                 renderPassDescriptor: MTLRenderPassDescriptor,
                                 commandBuffer: MTLCommandBuffer) throws
    {
        let kernelsJustChanged = kernelsChanged
        kernelsChanged = false
        let input: Port? = findPort(named: "inputStream")
        guard kernelsJustChanged || input?.valueDidChange == true else { return }

        guard let count = resolvedInput?.currentStream?.count else
        {
            for output in resolvedOutputs { output?.clearStream() }
            return
        }

        var uniforms = DecomposeVectorUniforms(count: UInt32(count.capacity))
        for (index, output) in resolvedOutputs.enumerated()
        {
            guard let output else { continue }
            try componentKernels[index].encode(uniforms: &uniforms, inputs: [resolvedInput], count: .init(count), outputType: .Float, output: output,
                                               label: "Stream Vector Decompose \(StreamVectorComposeNode.componentNames[index])",
                                               commandBuffer: commandBuffer, allocator: context.gpuAllocator)
        }
    }

    static func kernelSource(for elementType: PortType, component: Int) -> String
    {
        let swizzle = ["x", "y", "z", "w"][component]
        return StreamOperationKernel.source(
            inputs: [StreamKernelField(name: "vectors", elementType: elementType)],
            uniforms: """
            struct StreamOperationUniforms {
                uint count;
                uint reserved0;
                uint reserved1;
                uint reserved2;
            };
            """,
            helpers: "",
            outputType: .Float,
            body: "    value = inputs.vectors.read(id).\(swizzle);")
    }
}
