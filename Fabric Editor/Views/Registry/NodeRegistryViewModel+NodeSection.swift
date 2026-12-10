//
//  NodeRegistryViewModel+NodeSection.swift
//  Fabric Editor
//

import Foundation
import Fabric

extension NodeRegistryViewModel
{
    /// A complete list update. Navigation order is derived once from sections
    /// and cannot be edited independently of them.
    struct ListSnapshot
    {
        let sections: [NodeSection]
        let visibleNodes: [NodeClassWrapper]
        var selection: Set<UUID>

        init(sections: [NodeSection], selection: Set<UUID>)
        {
            self.sections = sections
            self.visibleNodes = sections.flatMap(\.nodes)
            self.selection = selection
        }
    }

    /// One section of the list: the visible nodes of one node type.
    struct NodeSection: Identifiable
    {
        let nodeType: Node.NodeType
        let nodes: [NodeClassWrapper]

        var id: Node.NodeType { self.nodeType }
    }
}
