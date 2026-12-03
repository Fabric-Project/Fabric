//
//  FloatAddNode.swift
//  Fabric
//
//  Created by Anton Marini on 5/2/25.
//

import Foundation
import Satin
import simd
import Metal

public class NumberBinaryOperator : Node
{
    override public static var name:String { "Number Math" }
    override public static var nodeType:Node.NodeType { .Parameter(parameterType: .Number) }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String { "Combines Number A and Number B: Add, Subtract, Multiply, Divide, Power, Minimum, Maximum or Modulo. Dividing or taking Modulo by 0 gives 0. Stream Math does the same to every element of a stream."}

    // Ports
    override public class func registerPorts(context: Context) -> [(name: String, port: Port)] {
        let ports = super.registerPorts(context: context)
        
        return ports +
        [
            ("inputNumber1", ParameterPort(parameter: FloatParameter("Number A", 0.0, .inputfield, "First operand for the binary operation"))),
            ("inputNumber2", ParameterPort(parameter: FloatParameter("Number B", 0.0, .inputfield, "Second operand for the binary operation"))),
            ("inputParam", ParameterPort(parameter: StringParameter("Operator", "Add", BinaryMathOperator.allCases.map(\.rawValue), .dropdown, "Mathematical operation to perform")) ),
            ("outputNumber", NodePort<Float>(name: "Number" , kind: .Outlet, description: "Result of the binary operation")),
        ]
    }
    
    // Port Proxy
    public var inputNumber1:ParameterPort<Float> { port(named: "inputNumber1") }
    public var inputNumber2:ParameterPort<Float> { port(named: "inputNumber2") }
    public var inputParam:ParameterPort<String> { port(named: "inputParam") }
    public var outputNumber:NodePort<Float> { port(named: "outputNumber") }
    
    private var mathOperator = BinaryMathOperator.Add
    
    override public func startExecution(renderer:GraphRenderer) throws
    {
        if let stringParam = self.inputParam.parameter as? StringParameter
        {
            stringParam.options = BinaryMathOperator.allCases.map(\.rawValue)
        }
        try super.startExecution(renderer: renderer)
    }
         
    override public func execute(renderer:GraphRenderer,
                                 executionInfo:GraphExecutionInfo,
                                 renderPassDescriptor: MTLRenderPassDescriptor,
                                 commandBuffer: MTLCommandBuffer)
    throws
    {
        if self.inputParam.valueDidChange,
           let param = self.inputParam.value,
           let mathOp = BinaryMathOperator(rawValue: param)
        {
            self.mathOperator = mathOp
        }
        
        if self.inputParam.valueDidChange
            || self.inputNumber1.valueDidChange
            || self.inputNumber2.valueDidChange,
           let number1 = self.inputNumber1.value
        {

            let number2 = self.inputNumber2.value ?? number1

            self.outputNumber.send(self.mathOperator.perform(lhs: number1,
                                                             rhs: number2) )
        }
    }
}
