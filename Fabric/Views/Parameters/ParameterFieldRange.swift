//
//  ParameterFieldRange.swift
//  Fabric
//

import Foundation
import Satin
import simd

/// Holds what an integer parameter's field writes to the parameter's range, read when the value is
/// written, as a node can move it (Routing's Index follows its route count). Satin gives an integer
/// input field made without a range all of int32, so only a declared range limits what can be typed.
/// A minimum above its maximum limits nothing.
public enum ParameterFieldRange
{
    public static func clamped<V: FixedWidthInteger>(_ value: V, for param: GenericParameter<V>) -> V
    {
        guard let ranged = param as? GenericParameterWithMinMax<V>, ranged.min <= ranged.max else { return value }
        return min(max(value, ranged.min), ranged.max)
    }

    /// Each component held to its own component's range.
    public static func clamped<V: SIMD>(_ value: V, for param: GenericParameter<V>) -> V
        where V.Scalar: FixedWidthInteger
    {
        guard let ranged = param as? GenericParameterWithMinMax<V> else { return value }
        var clamped = value
        for index in value.indices where ranged.min[index] <= ranged.max[index]
        {
            clamped[index] = min(max(value[index], ranged.min[index]), ranged.max[index])
        }
        return clamped
    }
}
