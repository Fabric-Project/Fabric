//
//  InspectorParametersTab.swift
//  Fabric
//

import SwiftUI
import Fabric
import UniformTypeIdentifiers

/// The inspector's first tab: the document's published parameters and a card
/// per selected node.
struct InspectorParametersTab: View
{
    let currentGraph: Graph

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

            // Read here rather than passed in: this view re-renders on its own
            // when connectionRevision changes, as deleting a node does, and a
            // snapshot from the parent would still hold the deleted node.
            // viewModelIfPresent covers ForEach closures run in the same
            // transaction as the delete.
            ForEach(currentGraph.selectedNodes) { node in
                if let nodeViewModel = currentGraph.viewModelIfPresent(for: node) {
                    SelectedNodeCard(nodeViewModel: nodeViewModel,
                                     fileContentTypes: Self.fileContentTypes(for: node))
                }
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
