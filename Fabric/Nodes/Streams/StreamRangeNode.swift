//
//  StreamRangeNode.swift
//  Fabric
//

import Foundation
import Satin

/// Whether each element of A lies between Minimum and Maximum, on the GPU.
public final class StreamRangeNode: StreamOperandNode
{
    override public class var name: String { "Stream Range" }
    override public class var nodeDescription: String { "Whether each element of A lies between Minimum and Maximum on the GPU, true or false per element. Include Minimum and Include Maximum count the bounds as inside; Invert gives true outside. A Minimum above Maximum is an empty range, never swapped. Minimum and Maximum are each a value or a stream, chosen in Settings." }

    override public class var strategyOptions: [any NodeStrategyOption] { [PortType.Float, PortType.Int] }

    override public func resultType(for strategy: PortType) -> PortType { .Bool }
    override public var primaryDescription: String { "The stream to test, one Result element per element" }
    override public var resultDescription: String { "Whether each element of A lies in the range, or outside it with Invert" }

    override public func operands(for strategy: PortType) -> [StreamOperand]
    {
        let maximum: PortValue = strategy == .Int ? .Int(1) : .Float(1)
        return [
            StreamOperand(key: "minimum", name: "Minimum", valueType: strategy, description: "The range's lower bound"),
            StreamOperand(key: "maximum", name: "Maximum", valueType: strategy, description: "The range's upper bound", defaultValue: maximum),
        ]
    }

    override public class var toggles: [StreamOperandToggle]
    {
        [StreamOperandToggle(key: "includeMinimum", name: "Include Minimum", description: "Whether an element equal to Minimum is inside", defaultValue: true),
         StreamOperandToggle(key: "includeMaximum", name: "Include Maximum", description: "Whether an element equal to Maximum is inside", defaultValue: true),
         StreamOperandToggle(key: "invert", name: "Invert", description: "Gives true outside the range instead", defaultValue: false)]
    }

    override public func kernelBody(for strategy: PortType, operation: String) -> String
    {
        """
            const bool aboveMinimum = includeMinimum ? a >= minimum : a > minimum;
            const bool belowMaximum = includeMaximum ? a <= maximum : a < maximum;
            value = (aboveMinimum && belowMaximum) != invert;
        """
    }
}
