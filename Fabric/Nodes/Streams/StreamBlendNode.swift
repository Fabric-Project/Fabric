//
//  StreamBlendNode.swift
//  Fabric
//

import Foundation
import Satin

/// Blends each element of Source toward the same element of Target on the GPU: Value Blend for
/// streams.
public final class StreamBlendNode: StreamOperandNode
{
    override public class var name: String { "Stream Blend" }
    override public class var nodeDescription: String { "Blends each element of Source toward the same element of Target by Blend Amount on the GPU, one Result element per element, as Value Blend does for values: 0 is Source, 1 is Target, and amounts outside 0 to 1 extrapolate. Every component blends in a straight line, Vector 4 rotations included. Target and Blend Amount are values or streams, chosen in Settings; the longest stream, Source included, sets the count: a shorter one repeats its last element, so a one-element one applies to every element. To read along one stream at a position, use Stream Interpolate. Choose the element type in Settings." }

    override public class var strategyOptions: [any NodeStrategyOption] { [PortType.Float, PortType.Vector2, PortType.Vector3, PortType.Vector4] }

    override public var primaryKey: String { "source" }
    override public var primaryName: String { "Source" }
    override public var primaryDescription: String { "What each element blends from, one Result element per element" }
    override public var resultDescription: String { "Each element of Source blended toward Target" }

    /// Target is a stream unless the settings say otherwise, as Blend morphs one stream into another;
    /// Blend Amount is a value.
    override public func defaultSource(for key: String) -> StreamOperandSource { key == "target" ? .stream : .value }

    override public func operands(for strategy: PortType) -> [StreamOperand]
    {
        [StreamOperand(key: "target", name: "Target", valueType: strategy, description: "What each element blends toward"),
         StreamOperand(key: "amount", name: "Blend Amount", valueType: .Float, description: "How far toward Target: 0 is Source, 1 is Target")]
    }

    override public func kernelBody(for strategy: PortType, operation: String) -> String
    {
        "    value = mix(source, target, amount);"
    }
}
