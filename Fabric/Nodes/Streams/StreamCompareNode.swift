//
//  StreamCompareNode.swift
//  Fabric
//

import Foundation
import Satin

/// Compares each element of A with B on the GPU, one Bool per element.
public final class StreamCompareNode: StreamOperandNode
{
    override public class var name: String { "Stream Compare" }
    override public class var nodeDescription: String { "Compares each element of A with B on the GPU, true or false per element. The operation is a parameter. B is a value or a stream, chosen in Settings; a one-element stream compares every element. For Float, Equal and Not Equal count elements within Tolerance of B as equal; the other operations ignore Tolerance." }

    override public class var strategyOptions: [any NodeStrategyOption] { [PortType.Float, PortType.Int] }

    public static let lessThan = "Less Than"
    public static let lessThanOrEqual = "Less Than or Equal"
    public static let greaterThan = "Greater Than"
    public static let greaterThanOrEqual = "Greater Than or Equal"
    public static let equal = "Equal"
    public static let notEqual = "Not Equal"

    override public class var operations: [String] { [lessThan, lessThanOrEqual, greaterThan, greaterThanOrEqual, equal, notEqual] }

    override public func resultType(for strategy: PortType) -> PortType { .Bool }
    override public var primaryDescription: String { "The stream to compare, one Result element per element" }
    override public var resultDescription: String { "Whether each element of A compares with B as the operation asks" }

    override public func operands(for strategy: PortType) -> [StreamOperand]
    {
        let b = StreamOperand(key: "b", name: "B", valueType: strategy, description: "What each element of A is compared with")
        guard strategy == .Float else { return [b] }
        return [b, StreamOperand(key: "tolerance", name: "Tolerance", valueType: .Float,
                                 description: "How far from B an element can be and still equal it, for Equal and Not Equal")]
    }

    override public func kernelBody(for strategy: PortType, operation: String) -> String
    {
        let floatEqual = strategy == .Float
        switch operation
        {
        case Self.lessThanOrEqual: return "    value = a <= b;"
        case Self.greaterThan: return "    value = a > b;"
        case Self.greaterThanOrEqual: return "    value = a >= b;"
        case Self.equal: return floatEqual ? "    value = abs(a - b) <= tolerance;" : "    value = a == b;"
        case Self.notEqual: return floatEqual ? "    value = !(abs(a - b) <= tolerance);" : "    value = a != b;"
        default: return "    value = a < b;"
        }
    }
}
