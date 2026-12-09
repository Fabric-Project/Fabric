//
//  SampleAndHoldNode.swift
//  Fabric
//
//  Created by Anton Marini on 10/16/25.
//

import Foundation
import Satin
import Metal
import simd

public class SampleAndHoldNode: TypeAgnosticNode
{
    public override class var name: String { "Sample and Hold" }
    override public class var nodeType: Node.NodeType { .Parameter(parameterType: .Router) }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String { "Samples any value type when enabled and holds it until reset. Choose the value type in Settings." }

    private static let dynamicPortNames: Set<String> = ["inputValue", "outputValue"]

    public var inputSample: ParameterPort<Bool> { port(named: "inputSample") }
    public var inputReset: ParameterPort<Bool>  { port(named: "inputReset") }

    private var heldValue: PortValue?

    override public class func registerPorts(context: Context) -> [(name: String, port: Port)]
    {
        super.registerPorts(context: context) + [
            ("inputSample", ParameterPort(parameter: BoolParameter("Sample", true,  .button, "When enabled, samples and holds the input value"))),
            ("inputReset",  ParameterPort(parameter: BoolParameter("Reset",  false, .button, "Reset the held value to nil"))),
        ]
    }

    public override func rebuildPorts(forStrategy strategy: (any NodeStrategyOption)?)
    {
        super.rebuildPorts(forStrategy: strategy)
        guard let portType = strategy as? PortType else { return }

        addOrReplaceDynamicPortPreservingIdentity(name: "inputValue",  displayName: "Value", portType: portType, kind: .Inlet,  description: "Value to sample and hold")
        addOrReplaceDynamicPortPreservingIdentity(name: "outputValue", displayName: "Value", portType: portType, kind: .Outlet, description: "The last sampled value")

        heldValue = nil

        let portOrder = ["inputValue", "outputValue", "inputSample", "inputReset"]
        let reordered: [Port] = portOrder.compactMap { name in let p: Port? = findPort(named: name); return p }
        if reordered.count == self.ports.count { reorderPorts(reordered) }
    }

    override public func execute(renderer: GraphRenderer,
                                 executionInfo: GraphExecutionInfo,
                                 renderPassDescriptor: MTLRenderPassDescriptor,
                                 commandBuffer: MTLCommandBuffer)
    throws
    {
        guard let inputValue:  Port = findPort(named: "inputValue"),
              let outputValue: Port = findPort(named: "outputValue") else { return }

        if inputValue.valueDidChange,
           let sampling = inputSample.value, sampling
        {
            heldValue = inputValue.snapshotValue()
            outputValue.sendBoxed(heldValue)
        }

        if inputReset.valueDidChange,
           let reset = inputReset.value, reset
        {
            heldValue = nil
            outputValue.sendBoxed(nil)
        }
    }
}
