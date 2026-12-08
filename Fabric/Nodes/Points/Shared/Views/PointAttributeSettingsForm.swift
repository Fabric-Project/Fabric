//
//  PointAttributeSettingsForm.swift
//  Fabric
//

import Foundation
import Satin
import SwiftUI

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
                    .onSubmit
                    {
                        // A name Points can't take stays in the field, flagged, and isn't applied.
                        guard customNameProblem == nil else { return }
                        settings.customAttribute.name = customName
                    }
                if let customNameProblem
                {
                    Text(customNameProblem)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                }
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

    private var customNameProblem: String?
    {
        PointsCustomAttribute.problem(adding: customName, to: [], requiringIdentifiers: false)
    }
}
