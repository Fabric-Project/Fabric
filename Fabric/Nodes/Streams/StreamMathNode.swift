//
//  StreamMathNode.swift
//  Fabric
//

import Foundation
import Satin

/// What Stream Math computes for each element, from A, B and C.
public enum StreamMathOperation: String, CaseIterable
{
    case add = "Add"
    case subtract = "Subtract"
    case multiply = "Multiply"
    case divide = "Divide"
    case multiplyAdd = "Multiply Add"
    case mix = "Mix"
    case minimum = "Minimum"
    case maximum = "Maximum"

    /// The Metal expression of `a`, `b` and `c`.
    var expression: String
    {
        switch self
        {
        case .add: return "a + b"
        case .subtract: return "a - b"
        case .multiply: return "a * b"
        case .divide: return "a / b"
        case .multiplyAdd: return "a + b * c"
        case .mix: return "mix(a, b, c)"
        case .minimum: return "min(a, b)"
        case .maximum: return "max(a, b)"
        }
    }
}

/// Elementwise math on streams on the GPU: A with B, and C where the operation takes it. B and C are
/// each a value or a stream, chosen in Settings.
public final class StreamMathNode: StreamOperandNode
{
    override public class var name: String { "Stream Math" }
    override public class var nodeDescription: String { "Elementwise math on streams on the GPU, one element of Result per element of A, component by component. Multiply Add is A + B × C and Mix blends A to B by C. The operation is a parameter; only Multiply Add and Mix use C. B and C are values or streams, chosen in Settings; a stream has one element, applied to every element, or as many as A. To apply a matrix to vectors, use Stream Transform. Choose the element type in Settings." }

    override public class var strategyOptions: [any NodeStrategyOption] { [PortType.Float, PortType.Vector2, PortType.Vector3, PortType.Vector4] }

    override public class var operations: [String] { StreamMathOperation.allCases.map(\.rawValue) }

    /// The operation, typed, through the Operation port.
    public var mathOperation: StreamMathOperation
    {
        get { StreamMathOperation(rawValue: operation) ?? .add }
        set { operation = newValue.rawValue }
    }

    override public func operands(for strategy: PortType) -> [StreamOperand]
    {
        [StreamOperand(key: "b", name: "B", valueType: strategy, description: "The second operand"),
         StreamOperand(key: "c", name: "C", valueType: strategy, description: "Multiply Add's multiplier of B, or Mix's blend from A to B; the other operations ignore it")]
    }

    override public func kernelBody(for strategy: PortType, operation: String) -> String
    {
        "    value = \((StreamMathOperation(rawValue: operation) ?? .add).expression);"
    }
}
