//
//  StreamRemapNode.swift
//  Fabric
//

import Foundation
import Satin

/// Maps each element of A from one interval to another, component by component, on the GPU.
public final class StreamRemapNode: StreamOperandNode
{
    override public class var name: String { "Stream Remap" }
    override public class var nodeDescription: String { "Maps each element of A from the input interval to the output interval on the GPU, component by component. Either interval may run backwards. Clamp keeps results inside the output interval; an input interval of no width gives Output Minimum. Each bound is a value or a stream, chosen in Settings." }

    override public class var strategyOptions: [any NodeStrategyOption] { [PortType.Float, PortType.Vector2, PortType.Vector3, PortType.Vector4] }

    override public var primaryDescription: String { "The stream to remap, one Result element per element" }
    override public var resultDescription: String { "Each element of A moved from the input interval to the output interval" }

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
            StreamOperand(key: "inputMinimum", name: "Input Minimum", valueType: strategy, description: "Where the input interval starts"),
            StreamOperand(key: "inputMaximum", name: "Input Maximum", valueType: strategy, description: "Where the input interval ends", defaultValue: one),
            StreamOperand(key: "outputMinimum", name: "Output Minimum", valueType: strategy, description: "What Input Minimum maps to"),
            StreamOperand(key: "outputMaximum", name: "Output Maximum", valueType: strategy, description: "What Input Maximum maps to", defaultValue: one),
        ]
    }

    override public class var toggles: [StreamOperandToggle]
    {
        [StreamOperandToggle(key: "clampResult", name: "Clamp", description: "Keeps each result inside the output interval", defaultValue: false)]
    }

    override public func kernelBody(for strategy: PortType, operation: String) -> String
    {
        let type = StreamKernel.metalType(strategy)
        return """
            const \(type) width = inputMaximum - inputMinimum;
            \(type) position = select((a - inputMinimum) / width, \(type)(0.0), width == \(type)(0.0));
            if (clampResult) { position = saturate(position); }
            value = outputMinimum + (outputMaximum - outputMinimum) * position;
        """
    }
}
