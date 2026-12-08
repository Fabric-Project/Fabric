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

    /// `attributes` as Points can take them: named, unique ignoring case, one to four components, no
    /// more than there are custom slots, and, when `requiringIdentifiers`, named as shader identifiers.
    static func normalized(_ attributes: [PointsCustomAttribute], requiringIdentifiers: Bool) -> [PointsCustomAttribute]
    {
        var seenNames = Set<String>()
        var result: [PointsCustomAttribute] = []
        for attribute in attributes
        {
            let name = attribute.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty,
                  !requiringIdentifiers || isIdentifier(name),
                  seenNames.insert(name.lowercased()).inserted,
                  result.count < AttributeName.customIndices.count
            else { continue }
            result.append(PointsCustomAttribute(name: name, components: min(max(attribute.components, 1), 4)))
        }
        return result
    }

    /// A name a shader can use as a field: Satin's rule, a letter then letters, digits or
    /// underscores, and not a word Metal reserves.
    static func isIdentifier(_ name: String) -> Bool
    {
        AttributeBindings.isShaderIdentifier(name) && !AttributeBindings.isReservedWord(name)
    }

    /// Why `name` can't join `existing`, in words for a settings view, or nil when it can: Satin's
    /// rule for names that bind together (none twice ignoring case, no Metal reserved word, a free
    /// slot for each), and, when `requiringIdentifiers`, a shader identifier. An empty name has no
    /// problem yet.
    static func problem(adding name: String, to existing: [PointsCustomAttribute], requiringIdentifiers: Bool) -> String?
    {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return nil }
        do
        {
            try AttributeBindings.validate(existing.map { AttributeName.custom($0.name) } + [.custom(name)])
        }
        catch
        {
            return error.localizedDescription
        }
        if requiringIdentifiers && !AttributeBindings.isShaderIdentifier(name)
        {
            return "Use letters, digits and underscores, starting with a letter"
        }
        return nil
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
