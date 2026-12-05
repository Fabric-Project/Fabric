//
//  PointsCustomAttributesEditor.swift
//  Fabric
//

import Foundation
import Satin
import SwiftUI

/// Lists custom point attributes, removes them, and adds one by name and component count.
struct PointsCustomAttributesEditor: View
{
    @Binding var attributes: [PointsCustomAttribute]
    @State private var newAttributeName = ""
    @State private var newAttributeComponents = 1

    var body: some View
    {
        VStack(alignment: .leading)
        {
            Text("Custom Attributes")
                .font(.headline)
            ForEach(attributes, id: \.name)
            { attribute in
                PointsCustomAttributeRow(attribute: attribute)
                {
                    attributes.removeAll { $0.name == attribute.name }
                }
            }

            HStack
            {
                TextField("Name", text: $newAttributeName)
                Picker("Components", selection: $newAttributeComponents)
                {
                    ForEach(1 ... 4, id: \.self) { components in
                        Text(components, format: .number).tag(components)
                    }
                }
                .labelsHidden()
                Button("Add", systemImage: "plus")
                {
                    attributes.append(PointsCustomAttribute(name: newAttributeName, components: newAttributeComponents))
                    newAttributeName = ""
                }
                .disabled(newAttributeName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }
}

struct PointsCustomAttributeRow: View
{
    let attribute: PointsCustomAttribute
    let remove: () -> Void

    var body: some View
    {
        HStack
        {
            Text(attribute.name)
            Spacer()
            Text("\(attribute.components) components")
                .foregroundStyle(.secondary)
            Button("Remove", systemImage: "minus", action: remove)
                .labelStyle(.iconOnly)
        }
    }
}
