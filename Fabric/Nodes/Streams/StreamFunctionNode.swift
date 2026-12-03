//
//  StreamFunctionNode.swift
//  Fabric
//

import Foundation
import Satin

/// Applies a function to each element of A on the GPU, component by component: Number Function's
/// functions, with its guards.
public final class StreamFunctionNode: StreamOperandNode
{
    override public class var name: String { "Stream Function" }
    override public class var nodeDescription: String { "Applies a function to each element of A on the GPU, component by component, one Result element per element: Sine, Cosine, Tangent, their inverses, Log, Log10, Exp or Abs. Arcsine and Arccosine clamp to -1 to 1; Log and Log10 of 0 or less give 0, as Number Function does. The function is a parameter. To combine two streams, use Stream Math. Choose the element type in Settings." }

    override public class var strategyOptions: [any NodeStrategyOption] { [PortType.Float, PortType.Vector2, PortType.Vector3, PortType.Vector4] }

    override public class var operations: [String] { UnaryMathOperator.allCases.map(\.rawValue) }
    override public class var operationLabel: String { "Function" }
    override public class var operationDescription: String { "The function applied to each element" }

    override public var primaryDescription: String { "The stream to apply the function to, one Result element per element" }
    override public var resultDescription: String { "The function of each element of A" }

    override public func kernelBody(for strategy: PortType, operation: String) -> String
    {
        let function = UnaryMathOperator(rawValue: operation) ?? .Sine
        return "    value = \(function.metalExpression("a", type: StreamKernel.metalType(strategy)));"
    }
}
