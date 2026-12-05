//
//  PointAttributeSettings.swift
//  Fabric
//

import Foundation
import Satin

/// Which attribute Get and Points Set Attribute read or write: a canonical one, whose stream type
/// they know, or a custom name with one to four components.
public struct PointAttributeSettings: NodeSettings
{
    public enum Attribute: String, Codable, CaseIterable, Sendable
    {
        case position = "Position"
        case normal = "Normal"
        case color = "Color"
        case texcoord = "Texture Coordinate"
        case size = "Size"
        case scale = "Scale"
        case rotation = "Rotation"
        case previousPosition = "Previous Position"
        case strokeStart = "Stroke Start"
        case custom = "Custom"
    }

    public var attribute: Attribute
    /// The name and components written when `attribute` is `.custom`; kept otherwise, so switching
    /// back finds it as it was.
    public var customAttribute: PointsCustomAttribute

    public init(attribute: Attribute, customAttribute: PointsCustomAttribute)
    {
        self.attribute = attribute
        self.customAttribute = customAttribute
    }

    /// Each point's color.
    public static let standard = PointAttributeSettings(attribute: .color, customAttribute: PointsCustomAttribute(name: "value", components: 1))

    // Saved flattened into the node's container, so the keys stay clear of `Node.CodingKeys`.
    enum CodingKeys: String, CodingKey
    {
        case attribute = "pointAttribute"
        case customAttribute = "customPointAttribute"
    }

    /// A custom name Points can take, or "value" in place of one they can't, with one to four components.
    func normalized() -> PointAttributeSettings
    {
        var result = self
        result.customAttribute = PointsCustomAttribute.normalized([customAttribute], requiringIdentifiers: false).first
            ?? PointsCustomAttribute(name: "value", components: min(max(customAttribute.components, 1), 4))
        return result
    }

    /// The attribute's name in Points.
    var name: AttributeName
    {
        switch attribute
        {
        case .position: return .position
        case .normal: return .normal
        case .color: return .color
        case .texcoord: return .texcoord
        case .size: return .size
        case .scale: return .scale
        case .rotation: return .rotation
        case .previousPosition: return .previousPosition
        case .strokeStart: return .strokeStart
        case .custom: return .custom(customAttribute.name)
        }
    }

    /// The stream it is read as or written from: the canonical attribute's own type (see
    /// `AttributeName.streamElementType`), or a custom one's components.
    var streamElementType: PortType
    {
        guard attribute == .custom else { return name.streamElementType ?? .Vector4 }
        return customAttribute.streamElementType
    }

    /// What the node and its stream port are called after.
    var displayName: String
    {
        attribute == .custom ? customAttribute.name : attribute.rawValue
    }
}
