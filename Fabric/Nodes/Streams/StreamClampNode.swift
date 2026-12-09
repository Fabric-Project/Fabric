//
//  StreamClampNode.swift
//  Fabric
//

import Foundation
import Satin
import simd

/// Keeps each element of A between Minimum and Maximum, component by component, on the GPU.
public final class StreamClampNode: StreamOperandNode
{
    override public class var name: String { "Stream Clamp" }
    override public class var nodeDescription: String { "Keeps each element of A between Minimum and Maximum on the GPU, component by component. Bounds the wrong way round are swapped, so the order never matters; a warning says so when both are values. Each bound is a value or a stream, chosen in Settings; a one-element stream applies to every element." }

    override public class var strategyOptions: [any NodeStrategyOption] { [PortType.Float, PortType.Vector2, PortType.Vector3, PortType.Vector4] }

    override public var primaryDescription: String { "The stream to clamp, one Result element per element" }
    override public var resultDescription: String { "Each element of A kept between the bounds" }

    override public func operands(for strategy: PortType) -> [StreamOperand]
    {
        let one: PortValue
        switch strategy
        {
        case .Vector2: one = .Vector2(.one)
        case .Vector3: one = .Vector3(.one)
        case .Vector4: one = .Vector4(.one)
        default: one = .Float(1)
        }
        return [
            StreamOperand(key: "minimum", name: "Minimum", valueType: strategy, description: "The lowest each component can be"),
            StreamOperand(key: "maximum", name: "Maximum", valueType: strategy, description: "The highest each component can be", defaultValue: one),
        ]
    }

    /// Swapped where the bounds are the wrong way round, component by component.
    override public func kernelBody(for strategy: PortType, operation: String) -> String
    {
        "    value = clamp(a, min(minimum, maximum), max(minimum, maximum));"
    }

    override public func valueWarning() -> String?
    {
        guard let minimum = Self.components(of: operandValue("minimum")),
              let maximum = Self.components(of: operandValue("maximum")),
              zip(minimum, maximum).contains(where: { $0 > $1 })
        else { return nil }
        return "Minimum is above Maximum, so they are swapped"
    }

    private static func components(of value: PortValue?) -> [Float]?
    {
        switch value
        {
        case .Float(let float): return [float]
        case .Vector2(let vector): return [vector.x, vector.y]
        case .Vector3(let vector): return [vector.x, vector.y, vector.z]
        case .Vector4(let vector): return [vector.x, vector.y, vector.z, vector.w]
        default: return nil
        }
    }
}
