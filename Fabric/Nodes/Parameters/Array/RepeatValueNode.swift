//
//  RepeatValueNode.swift
//  Fabric
//

import Foundation
import Satin
import simd
import Metal

public class RepeatValueNode<Value : PortValueRepresentable & ParameterValueType> : Node
{
    public override class var name: String { "\(Value.portType.rawValue) Repeat Value" }
    public override class var nodeType: Node.NodeType { .Parameter(parameterType: .Array) }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String { "Replicates a single \(Value.portType.rawValue) value into an array of the given count." }

    override public class func registerPorts(context: Context) -> [(name: String, port: Port)] {
        let ports = super.registerPorts(context: context)

        return ports +
        [
            ("inputValue", Value.makeDefaultParameterPort(name: "Value", description: "Value to place in every array element")),
            ("inputCount", ParameterPort(parameter: IntParameter("Count", 6, 0, StreamElementCount.fieldMaximum, .inputfield, "Number of elements to fill"))),
            ("outputArray", NodePort<ContiguousArray<Value>>(name: "Array", kind: .Outlet, description: "Array of length Count containing Value in every slot")),
        ]
    }

    // ParameterPort<T> is a subclass of NodePort<T>, so this accessor type is
    // compatible whether the concrete port is a ParameterPort or a NodePort.
    public var inputValue: NodePort<Value> { port(named: "inputValue") }
    public var inputCount: ParameterPort<Int> { port(named: "inputCount") }
    public var outputArray: NodePort<ContiguousArray<Value>> { port(named: "outputArray") }

    private var elementCount = StreamElementCount()

    override public func deriveStatuses() -> [NodeStatus] { elementCount.status.map { [$0] } ?? [] }

    public override func execute(renderer: GraphRenderer,
                                 executionInfo: GraphExecutionInfo,
                                 renderPassDescriptor: MTLRenderPassDescriptor,
                                 commandBuffer: MTLCommandBuffer)
    throws
    {
        guard self.inputValue.valueDidChange || self.inputCount.valueDidChange else { return }
        guard let value = self.inputValue.value, let rawCount = self.inputCount.value else { return }

        let count = elementCount.capped(rawCount, stride: MemoryLayout<Value>.stride, device: context.device, node: self)
        let output = ContiguousArray<Value>(repeating: value, count: count)
        self.outputArray.send(output)
    }
}
