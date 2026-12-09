//
//  StreamOperandToggle.swift
//  Fabric
//

import Foundation

/// An on-off parameter of a whole node, such as Stream Range's Invert: read by the kernel as a
/// `bool` named `key`, the same for every element.
public struct StreamOperandToggle: Equatable
{
    public let key: String
    public let name: String
    public let description: String
    public let defaultValue: Bool

    public init(key: String, name: String, description: String, defaultValue: Bool)
    {
        self.key = key
        self.name = name
        self.description = description
        self.defaultValue = defaultValue
    }
}
