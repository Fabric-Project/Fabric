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

    /// The Metal expression of `a`, `b` and `c`, of Metal type `type`. Dividing or taking Modulo by
    /// 0 gives 0 in that component, as Number Math does.
    func expression(type: String) -> String
    {
        switch self
        {
        case .add: return "a + b"
        case .subtract: return "a - b"
        case .multiply: return "a * b"
        case .divide: return "select(\(type)(0.0), a / b, b != \(type)(0.0))"
        case .multiplyAdd: return "a + b * c"
        // Fast math computes pow by logarithm, NaN for any negative base; precise matches Number Math.
        case .power: return "precise::pow(a, b)"
        case .minimum: return "min(a, b)"
        case .maximum: return "max(a, b)"
        case .modulo: return "select(\(type)(0.0), fmod(a, b), b != \(type)(0.0))"
        }
    }
}
