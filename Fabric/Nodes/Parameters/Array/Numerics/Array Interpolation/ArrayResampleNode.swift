//
//  ArrayResampleNode.swift
//  Fabric
//

import Foundation
import Satin
import simd
import Metal

public class ArrayResampleNode<Value: PortValueRepresentable & Lerpable>: Node
{
    public override class var name: String { "\(Value.portType.rawValue) Array Resample" }
    public override class var nodeType: Node.NodeType { .Parameter(parameterType: .Array) }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String { "Changes a \(Value.portType.rawValue) array's element count via index-domain linear interpolation. Handles both decimation (reducing count) and upsampling (increasing count) with the same code path." }

    override public class func registerPorts(context: Context) -> [(name: String, port: Port)] {
        let ports = super.registerPorts(context: context)

        return ports +
        [
            ("inputArray", NodePort<ContiguousArray<Value>>(name: "Array", kind: .Inlet, description: "Source array")),
            ("inputCount", ParameterPort(parameter: IntParameter("Count", 6, 0, StreamElementCount.fieldMaximum, .inputfield, "Desired output element count"))),
            ("outputArray", NodePort<ContiguousArray<Value>>(name: "Array", kind: .Outlet, description: "Resampled array of length Count")),
        ]
    }

    public var inputArray: NodePort<ContiguousArray<Value>> { port(named: "inputArray") }
    public var inputCount: ParameterPort<Int> { port(named: "inputCount") }
    public var outputArray: NodePort<ContiguousArray<Value>> { port(named: "outputArray") }

    private var elementCount = StreamElementCount()

    override public func deriveStatuses() -> [NodeStatus] { elementCount.status.map { [$0] } ?? [] }

    override public func execute(renderer: GraphRenderer,
                                 executionInfo: GraphExecutionInfo,
                                 renderPassDescriptor: MTLRenderPassDescriptor,
                                 commandBuffer: MTLCommandBuffer)
    throws
    {
        guard self.inputArray.valueDidChange || self.inputCount.valueDidChange else { return }
        guard let source = self.inputArray.value, !source.isEmpty,
              let requestedCount = self.inputCount.value, requestedCount > 0
        else {
            self.outputArray.send(ContiguousArray<Value>())
            return
        }

        let count = elementCount.capped(requestedCount, stride: MemoryLayout<Value>.stride, device: context.device, node: self)
        let output = source.resampled(count: count)
        self.outputArray.send(output)
    }
}
