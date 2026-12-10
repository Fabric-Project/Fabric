//
//  PointsCustomAttributesEditor.swift
//  Fabric
//

import Foundation
import Satin
import SwiftUI

/// Lists custom point attributes, removes them, and adds one by name and component count. A name
/// Points can't take is flagged as it's typed, and on any listed attribute, with the reason.
struct PointsCustomAttributesEditor: View
{
    @Binding var attributes: [PointsCustomAttribute]
    /// Names a kernel declares as fields must also be shader identifiers.
    let requiringIdentifiers: Bool
    @State private var newAttributeName = ""
    @State private var newAttributeComponents = 1

    var body: some View
    {
        VStack(alignment: .leading)
        {
            Text("Custom Attributes")
                .font(.headline)
            // Not ForEach(attributes.enumerated()): EnumeratedSequence is a RandomAccessCollection
            // only in the macOS 26 runtime, and the view's Body fails to resolve on macOS 15.
            ForEach(attributes, id: \.name)
            { attribute in
                let attributesBefore = Array(attributes.prefix { $0.name != attribute.name })
                PointsCustomAttributeRow(attribute: attribute,
                                         problem: PointsCustomAttribute.problem(adding: attribute.name, to: attributesBefore,
                                                                                requiringIdentifiers: requiringIdentifiers))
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
                .disabled(newAttributeName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || newAttributeProblem != nil)
            }
            if let newAttributeProblem
            {
                Text(newAttributeProblem)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var newAttributeProblem: String?
    {
        PointsCustomAttribute.problem(adding: newAttributeName, to: attributes, requiringIdentifiers: requiringIdentifiers)
    }
}

struct PointsCustomAttributeRow: View
{
    let attribute: PointsCustomAttribute
    /// Why Points can't take this attribute, such as a document saved before the rule; nil when it can.
    let problem: String?
    let remove: () -> Void

    var body: some View
    {
        HStack
        {
            Text(attribute.name)
            if let problem
            {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .labelStyle(.iconOnly)
                    .foregroundStyle(.yellow)
                    .help(problem)
            }
            Spacer()
            Text("\(attribute.components) components")
                .foregroundStyle(.secondary)
            Button("Remove", systemImage: "minus", action: remove)
                .labelStyle(.iconOnly)
        }
    }
}
