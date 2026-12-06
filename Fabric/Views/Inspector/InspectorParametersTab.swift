//
//  InspectorParametersTab.swift
//  Fabric
//

import SwiftUI
import UniformTypeIdentifiers

/// The inspector's first tab: the document's published parameters and a card
/// per selected node.
struct InspectorParametersTab: View
{
    let currentGraph: Graph
    let selectedNodes: [Node]

    var body: some View
    {
        InspectorStack
        {
            InspectorSection("Published")
            {
                ParameterGroupView(parameterGroup:currentGraph.publishedParameterGroup)
                    // publishedParameterGroup is a plain class rebuilt in
                    // place, invisible to observation — but every rebuild
                    // bumps connectionRevision, so re-identify just this
                    // view (not the whole inspector) to pick up the new params.
                    .id(currentGraph.connectionRevision)
            }

            InspectorSectionHeading("Selected")

            ForEach(selectedNodes) { node in
                SelectedNodeCard(nodeViewModel: currentGraph.viewModel(for: node),
                                 fileContentTypes: Self.fileContentTypes(for: node))
            }
        }
    }

    private static func fileContentTypes(for node: Node) -> [UTType]
    {
        if let dropTarget = type(of: node) as? any NodeFileLoadingProtocol.Type {
            return dropTarget.supportedContentTypes
        }
        return [.data]
    }
}
