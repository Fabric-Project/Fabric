//
//  StreamBroadcastNode.swift
//  Fabric
//

import Foundation
import Metal
import Satin
import simd

/// Makes a stream of one value repeated Count times. Each change of the value or the count
/// publishes a new buffer, so a stream already sent never changes; an unchanged one is sent once.
public final class StreamBroadcastNode: StrategyNode
{
    override public class var name: String { "Stream Broadcast" }
    override public class var nodeType: Node.NodeType { .Streams }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String { "Makes a stream of Count elements, each the same Value: a constant to feed a stream input, such as one color for every point. Choose the element type in Settings; Int values outside the 32-bit range are clamped." }

    override public class var strategyOptions: [any NodeStrategyOption] { PortType.streamElementTypes }

    override public class func registerPorts(context: Context) -> [(name: String, port: Port)]
    {
        super.registerPorts(context: context) + [
            ("inputCount", ParameterPort(parameter: IntParameter("Count", 1, .inputfield, "How many elements the stream has"))),
        ]
    }

    public var inputCount: ParameterPort<Int> { port(named: "inputCount") }

    public var elementType: PortType { strategyOption(as: PortType.self) ?? .Float }

    private var clampedValues = false
    /// Set by a type change, so the next execution publishes even with unchanged inputs.
    private var typeChanged = true

    override public func rebuildPorts(forStrategy strategy: (any NodeStrategyOption)?)
    {
        super.rebuildPorts(forStrategy: strategy)
        guard let elementType = strategy as? PortType else { return }

        addOrReplaceDynamicPortPreservingIdentity(name: "inputValue", displayName: "Value", portType: elementType,
                                                  kind: .Inlet, description: "The value every element has")
        addOrReplaceDynamicPortPreservingIdentity(name: "outputStream", displayName: "Stream", portType: .Stream(elementType: elementType),
                                                  kind: .Outlet, description: "Count elements, each Value")
        let portOrder = ["inputValue", "inputCount", "outputStream"]
        let reordered: [Port] = portOrder.compactMap { name in let port: Port? = findPort(named: name); return port }
        if reordered.count == ports.count { reorderPorts(reordered) }
        typeChanged = true
        setClampedValues(false)
    }

    private var elementCount = StreamElementCount()

    override public func deriveStatuses() -> [NodeStatus]
    {
        (clampedValues ? [.warning("The value was outside the 32-bit integer range and was clamped")] : []) + (elementCount.status.map { [$0] } ?? [])
    }

    private func setClampedValues(_ clamped: Bool)
    {
        guard clamped != clampedValues else { return }
        clampedValues = clamped
        invalidatePresentation()
    }

    override public func execute(renderer: GraphRenderer,
                                 executionInfo: GraphExecutionInfo,
                                 renderPassDescriptor: MTLRenderPassDescriptor,
                                 commandBuffer: MTLCommandBuffer) throws
    {
        switch elementType
        {
        case .Float:      try broadcast(Float.self)
        case .Int:        try broadcast(Int.self)
        case .Vector2:    try broadcast(simd_float2.self)
        case .Vector3:    try broadcast(simd_float3.self)
        case .Vector4:    try broadcast(simd_float4.self)
        case .Transform:  try broadcast(simd_float4x4.self)
        case .Bool:       try broadcast(Bool.self)
        default:          return
        }
    }

    private func broadcast<Element: GPUStreamElement>(_: Element.Type) throws
    {
        guard let input = findPort(named: "inputValue") as NodePort<Element>?,
              let output = findPort(named: "outputStream") as NodePort<GPUStream<Element>>?
        else { return }
        let changed = typeChanged || input.valueDidChange || inputCount.valueDidChange
        typeChanged = false
        guard changed else { return }

        guard let value = input.value else
        {
            setClampedValues(false)
            output.send(nil)
            return
        }

        let count = elementCount.capped(inputCount.value ?? 1, stride: MemoryLayout<Element>.stride, device: context.device, node: self)
        let published = try Element.publishStream(ContiguousArray(repeating: value, count: count), allocator: context.gpuAllocator)
        setClampedValues(published.clamped)
        output.send(try GPUStream(attribute: published.attribute), force: true)
    }
}
