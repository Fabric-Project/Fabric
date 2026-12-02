//
//  PointAttributeSettings.swift
//  Fabric
//

import Foundation
import Satin
import SwiftUI

/// Which attribute Get and Set Point Attribute read or write: a canonical one, whose stream type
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
        case .custom: return .custom(customAttribute.name)
        }
    }

    /// The stream it is read as or written from: the canonical attribute's own type, or a custom one's components.
    var streamElementType: PortType
    {
        switch attribute
        {
        case .size: return .Float
        case .texcoord: return .Vector2
        case .position, .normal, .scale, .previousPosition: return .Vector3
        // A rotation is a unit quaternion x y z w, as a Vector 4 stream, so any Vector 4 stream connects.
        case .color, .rotation: return .Vector4
        case .custom:
            switch customAttribute.components
            {
            case 1: return .Float
            case 2: return .Vector2
            case 3: return .Vector3
            default: return .Vector4
            }
        }
    }

    /// What the node and its stream port are called after.
    var displayName: String
    {
        attribute == .custom ? customAttribute.name : attribute.rawValue
    }
}

// MARK: - Settings Form

/// Picks a `PointAttributeSettings`' attribute, and a custom one's name and components, for Get and
/// Set Point Attribute.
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
