//
//  PointsSettingsForm.swift
//  Fabric
//

import Foundation
import Satin
import SwiftUI

/// The toggles and custom attributes of a `PointsSettings`, for every node that takes one.
struct PointsSettingsForm: View
{
    @Binding var settings: PointsSettings
    let caption: String
    /// Track Motion and Previous Positions, for a node that publishes points.
    var showsMotion = false

    var body: some View
    {
        VStack(alignment: .leading)
        {
            Text(caption)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Toggle("Normals", isOn: $settings.hasNormals)
            Toggle("Colors", isOn: $settings.hasColors)
            Toggle("Sizes", isOn: $settings.hasSizes)
            Toggle("Texture Coordinates", isOn: $settings.hasTexcoords)
            Toggle("Scales", isOn: $settings.hasScales)
            Toggle("Rotations", isOn: $settings.hasRotations)
            Toggle("Stroke Starts", isOn: $settings.hasStrokeStarts)

            if showsMotion
            {
                Divider()
                Toggle("Track Motion", isOn: $settings.tracksMotion)
                    .help("Gives each point where it was last frame, matched by index, for velocity and motion blur")
                Toggle("Previous Positions", isOn: $settings.hasPreviousPositions)
                    .help("An input for each point's previous position, for points whose order changes, such as particles Stream Compact packs")
            }

            Divider()

            PointsCustomAttributesEditor(attributes: $settings.customAttributes, requiringIdentifiers: false)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
    }
}
