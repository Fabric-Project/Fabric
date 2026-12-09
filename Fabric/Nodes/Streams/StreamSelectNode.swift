//
//  StreamSelectNode.swift
//  Fabric
//

import Foundation
import Satin

/// Picks each element from A or B by a Bool condition stream on the GPU: A where Condition is
/// true, B elsewhere. With Stream Feedback it respawns: keep a particle's position while Stream
/// Compare finds its life above zero, take a fresh one where it isn't.
public final class StreamSelectNode: StreamOperandNode
{
    override public class var name: String { "Stream Select" }
    override public class var nodeDescription: String { "Picks each element from A where Condition is true, and from B elsewhere, one element per element. Make Condition with Stream Compare, Stream Range or Stream Logic. A and B are streams or values, chosen in Settings; the longest stream, Condition included, sets the count: a shorter one repeats its last element, so a one-element one applies to every element. Choose the element type in Settings." }

    override public class var strategyOptions: [any NodeStrategyOption] { PortType.streamElementTypes }

    override public var primaryKey: String { "condition" }
    override public var primaryName: String { "Condition" }
    override public var primaryDescription: String { "Picks A where it is true, B where it is false; one Result element per element" }
    override public var resultDescription: String { "One element per element" }

    override public func primaryType(for strategy: PortType) -> PortType { .Bool }

    /// A and B are streams unless the settings say otherwise, as Select picks between streams.
    override public func defaultSource(for key: String) -> StreamOperandSource { .stream }

    override public func operands(for strategy: PortType) -> [StreamOperand]
    {
        [StreamOperand(key: "a", name: "A", valueType: strategy, description: "Picked where Condition is true"),
         StreamOperand(key: "b", name: "B", valueType: strategy, description: "Picked where Condition is false")]
    }

    override public func kernelBody(for strategy: PortType, operation: String) -> String
    {
        "    value = condition ? a : b;"
    }

    public var inputCondition: NodePort<GPUStream<Bool>> { port(named: "inputCondition") }
}
