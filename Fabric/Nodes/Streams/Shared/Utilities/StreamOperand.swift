//
//  StreamOperand.swift
//  Fabric
//

import Foundation

/// One secondary operand: `key` names it in the kernel, a Metal identifier, and its ports;
/// `valueType` is its type, the stream's element type in Stream mode.
public struct StreamOperand: Equatable
{
    public let key: String
    public let name: String
    public let valueType: PortType
    public let description: String
    /// What a new Value port starts at; nil for the type's own default.
    public let defaultValue: PortValue?

    public init(key: String, name: String, valueType: PortType, description: String, defaultValue: PortValue? = nil)
    {
        self.key = key
        self.name = name
        self.valueType = valueType
        self.description = description
        self.defaultValue = defaultValue
    }

    public static func == (lhs: StreamOperand, rhs: StreamOperand) -> Bool
    {
        lhs.key == rhs.key && lhs.name == rhs.name && lhs.valueType == rhs.valueType && lhs.description == rhs.description
    }
}
