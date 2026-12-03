//
//  StreamLogicNode.swift
//  Fabric
//

import Foundation
import Satin

/// Boolean logic on Bool streams on the GPU, one Bool per element of A.
public final class StreamLogicNode: StreamOperandNode
{
    override public class var name: String { "Stream Logic" }
    override public class var nodeDescription: String { "Boolean logic on Bool streams on the GPU, one element per element of A. The operation is a parameter. And, Or and Xor combine A with B, a value or a stream chosen in Settings; a one-element stream applies to every element. Not inverts A and ignores B." }

    override public class var strategyOptions: [any NodeStrategyOption] { [PortType.Bool] }

    public static let and = "And"
    public static let or = "Or"
    public static let xor = "Xor"
    public static let not = "Not"

    override public class var operations: [String] { [and, or, xor, not] }

    override public var primaryDescription: String { "The Bool stream to combine, one Result element per element" }

    override public func operands(for strategy: PortType) -> [StreamOperand]
    {
        [StreamOperand(key: "b", name: "B", valueType: .Bool, description: "What each element of A is combined with; Not ignores it")]
    }

    override public func kernelBody(for strategy: PortType, operation: String) -> String
    {
        switch operation
        {
        case Self.or: return "    value = a || b;"
        case Self.xor: return "    value = a != b;"
        case Self.not: return "    value = !a;"
        default: return "    value = a && b;"
        }
    }
}
