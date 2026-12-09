//
//  RegistryNodeSection.swift
//  Fabric Editor
//

import SwiftUI
import Fabric

/// One node type's section of the registry list.
struct RegistryNodeSection: View
{
    let section: NodeRegistryViewModel.NodeSection

    var body: some View
    {
        Section(header: Text(section.nodeType.description))
        {
            ForEach(section.nodes) { node in
                RegistryNodeRow(node: node)
                    .tag(node.id)
                    .id(node.id)
                    .draggable(NodeRegistryDragData(wrapperID: node.id))
            }
        }
    }
}
