//
//  StreamRampNode.swift
//  Fabric
//

import Foundation
import Satin

/// Eases from Start to End by each element of Fraction on the GPU, every component by the same curve.
public final class StreamRampNode: StreamOperandNode
{
    override public class var name: String { "Stream Ramp" }
    override public class var nodeDescription: String { "Eases from Start to End by each element of Fraction on the GPU, one Result element per element, every component by the same curve. Fraction is held between 0 and 1; curves such as Back and Elastic overshoot Start and End between them. The easing is a parameter, the tween nodes' own curves from Satin. Start and End are values or streams, chosen in Settings; changing the element type puts them back to 0 and 1." }

    override public class var strategyOptions: [any NodeStrategyOption] { [PortType.Float, PortType.Vector2, PortType.Vector3, PortType.Vector4] }

    /// The easing names, as the tween nodes list them; Linear first.
    override public class var operations: [String] { TweenEasing.titles }
    override public class var operationLabel: String { "Easing" }
    override public class var operationDescription: String { "The curve from Start to End" }

    override public var primaryKey: String { "fraction" }
    override public var primaryName: String { "Fraction" }
    override public var primaryDescription: String { "How far from Start to End, 0 to 1, one Result element per element" }
    override public var resultDescription: String { "Start eased to End by each element of Fraction" }

    override public func primaryType(for strategy: PortType) -> PortType { .Float }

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
            StreamOperand(key: "start", name: "Start", valueType: strategy, description: "The value at Fraction 0"),
            StreamOperand(key: "end", name: "End", valueType: strategy, description: "The value at Fraction 1", defaultValue: one),
        ]
    }

    override public func kernelHelpers(for strategy: PortType) -> String
    {
        Self.satinEasingSource ?? ""
    }

    /// Satin's easing curves, the same formulas the tween nodes run on the CPU; nil when the file
    /// can't be read, so the kernel fails to compile and says so.
    private static let satinEasingSource: String? = getPipelinesLibraryURL("Easing.metal").flatMap { try? MetalFileCompiler(watch: false).parse($0) }

    override public func kernelBody(for strategy: PortType, operation: String) -> String
    {
        let easing = TweenEasing.map[operation] ?? .linear
        return "    value = start + (end - start) * \(easing.metalFunctionName)(saturate(fraction));"
    }
}
