//
//  FloatAddNode.swift
//  Fabric
//
//  Created by Anton Marini on 5/2/25.
//

import Foundation


import Foundation
import Satin
import simd
import Metal

public class NumberUnaryOperator : Node
{
    override public class var name:String { "Number Function" }
    override public class var nodeType:Node.NodeType { .Parameter(parameterType: .Number) }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String { "Applies a function to Number: Sine, Cosine, Tangent, their inverses, Log, Log10, Exp or Abs. Arcsine and Arccosine clamp Number to -1 to 1; Log and Log10 of 0 or less give 0. Stream Function does the same to every element of a stream."}

    // Ports
    override public class func registerPorts(context: Context) -> [(name: String, port: Port)] {
        let ports = super.registerPorts(context: context)
        
        return ports +
        [
            ("inputNumber", ParameterPort(parameter: FloatParameter("Number", 0.0, .inputfield, "Input value for the unary operation"))),
            ("inputParam", ParameterPort(parameter: StringParameter("Operator", "Sine", UnaryMathOperator.allCases.map(\.rawValue), .dropdown, "Mathematical function to apply")) ),
            ("outputNumber", NodePort<Float>(name: "Number" , kind: .Outlet, description: "Result of the unary operation")),
        ]
    }
    
    // Port Proxy
    public var inputNumber:ParameterPort<Float> { port(named: "inputNumber") }
    public var inputParam:ParameterPort<String> { port(named: "inputParam") }
    public var outputNumber:NodePort<Float> { port(named: "outputNumber") }
        
    private var mathOperator = UnaryMathOperator.Sine
    
    override public func execute(renderer:GraphRenderer,
                                 executionInfo:GraphExecutionInfo,
                                 renderPassDescriptor: MTLRenderPassDescriptor,
                                 commandBuffer: MTLCommandBuffer)
    throws
    {
        if  self.inputParam.valueDidChange,
            let param = self.inputParam.value,
            let mathOp = UnaryMathOperator(rawValue: param)
        {
            self.mathOperator = mathOp
        }
        
        if self.inputNumber.valueDidChange || self.inputParam.valueDidChange,
           let number = self.inputNumber.value
        {
            self.outputNumber.send(  self.mathOperator.perform(number) )

        }
        
    }
}
