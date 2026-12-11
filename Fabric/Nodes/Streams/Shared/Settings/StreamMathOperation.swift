//
//  StreamMathOperation.swift
//  Fabric
//

import Foundation

/// What Stream Math computes for each element, from A, B and C.
public enum StreamMathOperation: String, CaseIterable
{
    case add = "Add"
    case subtract = "Subtract"
    case multiply = "Multiply"
    case divide = "Divide"
    case power = "Power"
    case minimum = "Minimum"
    case maximum = "Maximum"
    case modulo = "Modulo"
    case multiplyAdd = "Multiply Add"

    /// The Metal expression of `a`, `b` and `c`, of Metal type `type`: Number Math's for every
    /// operation it shares, so dividing or taking Modulo by 0 gives 0 in that component there too.
    func expression(type: String) -> String
    {
        switch self
        {
        case .add: return BinaryMathOperator.Add.metalExpression("a", "b", type: type)
        case .subtract: return BinaryMathOperator.Subtract.metalExpression("a", "b", type: type)
        case .multiply: return BinaryMathOperator.Multiply.metalExpression("a", "b", type: type)
        case .divide: return BinaryMathOperator.Divide.metalExpression("a", "b", type: type)
        case .power: return BinaryMathOperator.Power.metalExpression("a", "b", type: type)
        case .minimum: return BinaryMathOperator.Minimum.metalExpression("a", "b", type: type)
        case .maximum: return BinaryMathOperator.Maximum.metalExpression("a", "b", type: type)
        case .modulo: return BinaryMathOperator.Modulo.metalExpression("a", "b", type: type)
        // One fused multiply-add instruction: A × B + C, so C = 0 is Multiply and B = 1 is Add.
        case .multiplyAdd: return "fma(a, b, c)"
        }
    }
}
