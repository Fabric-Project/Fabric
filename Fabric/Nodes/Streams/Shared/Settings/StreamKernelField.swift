//
//  StreamKernelField.swift
//  Fabric
//

import Foundation

/// A named stream a compute kernel reads or writes: an input port and `inputs.<name>`, or an output
/// port and `out.<name>`.
public struct StreamKernelField: Codable, Equatable, Hashable, Sendable
{
    public var name: String
    /// The element type's name, one of `PortType.streamElementTypes`, as settings save it.
    public var elementTypeName: String

    public init(name: String, elementType: PortType)
    {
        self.name = name
        self.elementTypeName = elementType.rawValue
    }

    public var elementType: PortType { PortType(rawValue: elementTypeName) ?? .Float }

    /// `fields` a kernel can declare: named as shader identifiers, unique, not one of `reserved`,
    /// of a stream element type, and no more than `limit`.
    static func normalized(_ fields: [StreamKernelField], reserved: Set<String>, limit: Int) -> [StreamKernelField]
    {
        var seen = reserved
        var result: [StreamKernelField] = []
        for field in fields
        {
            let name = field.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard PointsCustomAttribute.isIdentifier(name),
                  seen.insert(name).inserted,
                  let elementType = PortType(rawValue: field.elementTypeName),
                  PortType.streamElementTypes.contains(elementType),
                  result.count < limit
            else { continue }
            result.append(StreamKernelField(name: name, elementType: elementType))
        }
        return result
    }
}
