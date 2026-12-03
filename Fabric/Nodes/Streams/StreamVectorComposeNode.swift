//
//  StreamVectorComposeNode.swift
//  Fabric
//

import Foundation
import Metal
import Satin
import simd

/// Builds a Vector 2, 3 or 4 stream on the GPU from one Float stream per component.
public final class StreamVectorComposeNode: StrategyNode
{
    override public class var name: String { "Stream Vector Compose" }
    override public class var nodeType: Node.NodeType { .Streams }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String { "Builds a vector stream on the GPU from one Float stream per component: X and Y, then Z and W as the vector type in Settings adds them. An unwired component is 0. The first wired input sets the count; the others must have the same count, or a single element that applies to every one. Inverse of Stream Vector Decompose." }

    override public class var strategyOptions: [any NodeStrategyOption] { [PortType.Vector2, PortType.Vector3, PortType.Vector4] }

    static let componentNames = ["X", "Y", "Z", "W"]
    static func componentCount(of elementType: PortType) -> Int
    {
        switch elementType
        {
        case .Vector2: return 2
        case .Vector3: return 3
        default: return 4
        }
    }

    public var elementType: PortType { strategyOption(as: PortType.self) ?? .Vector2 }

    private let operationKernel = StreamOperationKernel()
    private var kernelChanged = true
    private var executionStatus: NodeStatus?

    // Resolved when the vector type changes, so execution looks up nothing.
    private var resolvedInputs: [(any GPUStreamPort)?] = []
    private var resolvedOutput: (any GPUStreamPort)?

    private struct ComposeVectorUniforms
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

        let components = Self.componentCount(of: elementType)
        for (index, component) in Self.componentNames.enumerated()
        {
            let portName = "input" + component
            if index < components
            {
                addOrReplaceDynamicPortPreservingIdentity(name: portName, displayName: component, portType: .Stream(elementType: .Float),
                                                          kind: .Inlet, description: "Each vector's \(component.lowercased())")
            }
            else if let unused: Port = findPort(named: portName)
            {
                removePort(unused)
            }
        }
        addOrReplaceDynamicPortPreservingIdentity(name: "outputStream", displayName: "Vectors", portType: .Stream(elementType: elementType),
                                                  kind: .Outlet, description: "One vector per element")

        let portOrder = Self.componentNames.prefix(components).map { "input" + $0 } + ["outputStream"]
        let reordered: [Port] = portOrder.compactMap { name in let port: Port? = findPort(named: name); return port }
        if reordered.count == ports.count { reorderPorts(reordered) }

        resolvedInputs = Self.componentNames.prefix(components).map { component in let port: Port? = findPort(named: "input" + component); return port as? any GPUStreamPort }
        let output: Port? = findPort(named: "outputStream")
        resolvedOutput = output as? any GPUStreamPort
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
        guard kernelJustChanged || inputsChanged, let output = resolvedOutput else { return }

        let counts = resolvedInputs.map { $0?.currentStream?.count }
        guard let count = counts.lazy.compactMap({ $0 }).first else
        {
            setExecutionStatus(nil)
            output.clearStream()
            return
        }
        // The same count, or one element that applies to every one.
        if let mismatched = counts.firstIndex(where: { $0 != nil && $0 != count && $0 != .known(1) })
        {
            setExecutionStatus(.error("\(Self.componentNames[mismatched]) has a different count from the first wired input"))
            output.clearStream()
            return
        }
        setExecutionStatus(nil)

        var uniforms = ComposeVectorUniforms(count: UInt32(count.capacity))
        try operationKernel.encode(uniforms: &uniforms, inputs: resolvedInputs, count: count, outputType: elementType, output: output,
                                   label: "Stream Vector Compose", commandBuffer: commandBuffer, allocator: context.gpuAllocator)
    }

    static func kernelSource(for elementType: PortType) -> String
    {
        let components = componentNames.prefix(componentCount(of: elementType)).map { $0.lowercased() }
        let reads = components.map { "fabricOperand(inputs.\($0), id, float(0.0))" }.joined(separator: ", ")
        return StreamOperationKernel.source(
            inputs: components.map { StreamKernelField(name: $0, elementType: .Float) },
            uniforms: """
            struct StreamOperationUniforms {
                uint count;
                uint reserved0;
                uint reserved1;
                uint reserved2;
            };
            """,
            helpers: "",
            outputType: elementType,
            body: "    value = \(StreamKernel.metalType(elementType))(\(reads));")
    }
}
