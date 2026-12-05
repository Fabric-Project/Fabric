//
//  PointsCustomAttribute.swift
//  Fabric
//

import Foundation
import Satin

/// A named per-point attribute of one to four floats, beyond the standard ones.
public struct PointsCustomAttribute: Codable, Equatable, Hashable, Sendable
{
    public var name: String
    /// 1 to 4: a Float, Vector 2, Vector 3 or Vector 4 array input.
    public var components: Int

    public init(name: String, components: Int)
    {
        self.name = name
        self.components = components
    }

    /// `attributes` as Points can take them: named, unique, one to four components, no more than
    /// there are custom slots, and, when `requiringIdentifiers`, named as shader identifiers.
    static func normalized(_ attributes: [PointsCustomAttribute], requiringIdentifiers: Bool) -> [PointsCustomAttribute]
    {
        var seenNames = Set<String>()
        var result: [PointsCustomAttribute] = []
        for attribute in attributes
        {
            let name = attribute.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty,
                  !requiringIdentifiers || isIdentifier(name),
                  seenNames.insert(name).inserted,
                  result.count < AttributeName.customIndices.count
            else { continue }
            result.append(PointsCustomAttribute(name: name, components: min(max(attribute.components, 1), 4)))
        }
        return result
    }

    /// A letter or underscore, then letters, digits or underscores.
    static func isIdentifier(_ name: String) -> Bool
    {
        guard let first = name.unicodeScalars.first, first == "_" || (first.isASCII && first.properties.isAlphabetic) else { return false }
        return name.unicodeScalars.allSatisfy { $0 == "_" || ($0.isASCII && ($0.properties.isAlphabetic || $0.properties.numericType != nil)) }
    }

    /// The stream this attribute is read as or written from, by its components.
    var streamElementType: PortType
    {
        switch components
        {
        case 1: return .Float
        case 2: return .Vector2
        case 3: return .Vector3
        default: return .Vector4
        }
    }

    /// The registry key of this attribute's port, after `prefix`. The component count is part of
    /// the key, so a key's port type never changes.
    func portName(prefix: String) -> String
    {
        prefix + name + "." + String(components)
    }
}
