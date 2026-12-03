//
//  PointAttributeSettings.swift
//  Fabric
//

import Foundation
import Satin
import SwiftUI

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
        switch customAttribute.components
        {
        case 1: return .Float
        case 2: return .Vector2
        case 3: return .Vector3
        default: return .Vector4
        }
    }

    /// What the node and its stream port are called after.
    var displayName: String
    {
        attribute == .custom ? customAttribute.name : attribute.rawValue
    }
}

extension AttributeName
{
    /// The stream a canonical attribute is read as or written from, from its declared type
    /// (`canonicalType`): Bool for one uint8, else Float to Vector 4 by its float components. A
    /// rotation, a unit quaternion x y z w, is a Vector 4 stream, so any Vector 4 stream connects.
    /// Nil for one no stream carries, and for custom names, which declare their own components.
    var streamElementType: PortType?
    {
        guard let type = canonicalType, let scalar = type.scalars.first else { return nil }
        switch (scalar, type.components)
        {
        case (.uint8, 1): return .Bool
        case (.float32, 1): return .Float
        case (.float32, 2): return .Vector2
        case (.float32, 3): return .Vector3
        case (.float32, 4): return .Vector4
        default: return nil
        }
    }
}

// MARK: - Settings Form

/// Picks a `PointAttributeSettings`' attribute, and a custom one's name and components, for Get and
/// Points Set Attribute.
struct PointAttributeSettingsForm: View
{
    @Binding var settings: PointAttributeSettings
    let caption: String
    /// The custom name as typed, set on Return, so the name isn't replaced while it's empty.
    @State private var customName = ""

    var body: some View
    {
        VStack(alignment: .leading)
        {
            Text(caption)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Picker("Attribute", selection: $settings.attribute)
            {
                ForEach(PointAttributeSettings.Attribute.allCases, id: \.self) { attribute in
                    Text(attribute.rawValue).tag(attribute)
                }
            }

            if settings.attribute == .custom
            {
                TextField("Name", text: $customName)
                    .onSubmit { settings.customAttribute.name = customName }
                Picker("Components", selection: $settings.customAttribute.components)
                {
                    ForEach(1 ... 4, id: \.self) { components in
                        Text(components, format: .number).tag(components)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
        .onAppear { customName = settings.customAttribute.name }
        .onChange(of: settings.customAttribute.name) { _, name in customName = name }
    }
}
