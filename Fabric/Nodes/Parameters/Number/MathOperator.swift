//
//  MathOperator.swift
//  Fabric
//
//  Created by Anton Marini on 5/18/25.
//

import Foundation



enum UnaryMathOperator: String, CaseIterable
{
    case Sine
    case Cosine
    case Tangent
    case Arcsine
    case Arccosine
    case Arctangent
    case Log
    case Log10
    case Exp
    case Abs
    
    func perform(_ lhs: Float) -> Float
    {
        switch self
        {
        case .Sine: return sin(lhs)
        case .Cosine: return cos(lhs)
        case .Tangent: return tan(lhs)
        case .Arcsine: return asin(max(-1, min(1, lhs)))
        case .Arccosine: return acos(max(-1, min(1, lhs)))
        case .Arctangent: return atan(lhs)
        case .Log: return lhs > 0 ? logf(lhs) : 0
        case .Log10: return lhs > 0 ? log10f(lhs) : 0
        case .Exp: return expf(lhs)
        case .Abs: return fabsf(lhs)
        }
    }

    /// The Metal expression applying this function to `operand`, of Metal type `type`, component by
    /// component, with `perform`'s guards: what Stream Function runs.
    func metalExpression(_ operand: String, type: String) -> String
    {
        switch self
        {
        case .Sine: return "sin(\(operand))"
        case .Cosine: return "cos(\(operand))"
        case .Tangent: return "tan(\(operand))"
        case .Arcsine: return "asin(clamp(\(operand), \(type)(-1.0), \(type)(1.0)))"
        case .Arccosine: return "acos(clamp(\(operand), \(type)(-1.0), \(type)(1.0)))"
        case .Arctangent: return "atan(\(operand))"
        case .Log: return "select(\(type)(0.0), log(\(operand)), \(operand) > \(type)(0.0))"
        case .Log10: return "select(\(type)(0.0), log10(\(operand)), \(operand) > \(type)(0.0))"
        case .Exp: return "exp(\(operand))"
        case .Abs: return "abs(\(operand))"
        }
    }
}

enum BinaryMathOperator: String, CaseIterable
{
    case Add
    case Subtract
    case Multiply
    case Divide
    case Power
    case Minimum
    case Maximum
    case Modulo
        
    func perform(lhs: Float, rhs: Float) -> Float
    {
        switch self
        {
        case .Add: return lhs + rhs
        case .Subtract: return lhs - rhs
        case .Multiply: return lhs * rhs
        case .Divide: return rhs != 0 ? lhs / rhs : 0
        case .Power: return pow(lhs, rhs)
        case .Minimum: return min(lhs, rhs)
        case .Maximum: return max(lhs, rhs)
        case .Modulo: return rhs != 0 ? fmod(lhs, rhs) : 0
        }
    }

    /// The Metal expression applying this operator to `lhs` and `rhs`, of Metal type `type`, component
    /// by component, with `perform`'s guards: what Stream Math runs.
    func metalExpression(_ lhs: String, _ rhs: String, type: String) -> String
    {
        switch self
        {
        case .Add: return "\(lhs) + \(rhs)"
        case .Subtract: return "\(lhs) - \(rhs)"
        case .Multiply: return "\(lhs) * \(rhs)"
        case .Divide: return "select(\(type)(0.0), \(lhs) / \(rhs), \(rhs) != \(type)(0.0))"
        // Fast math computes pow by logarithm, NaN for any negative base; precise matches perform.
        case .Power: return "precise::pow(\(lhs), \(rhs))"
        case .Minimum: return "min(\(lhs), \(rhs))"
        case .Maximum: return "max(\(lhs), \(rhs))"
        case .Modulo: return "select(\(type)(0.0), fmod(\(lhs), \(rhs)), \(rhs) != \(type)(0.0))"
        }
    }
}

enum BinaryMathLogicOperator: String, CaseIterable
{
    case Equals
    case GreaterThan
    case GreaterThanEquals
    case LessThan
    case LessThanEquals
    
    func perform(lhs: Float, rhs: Float) -> Bool
    {
        switch self
        {
        case .Equals:
            return lhs == rhs
            
        case .GreaterThan:
            return lhs > rhs
            
        case .GreaterThanEquals:
            return lhs >= rhs
            
        case .LessThan:
            return lhs < rhs
            
        case .LessThanEquals:
            return lhs <= rhs
        }
    }
}
