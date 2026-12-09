//
//  NodeRegistryViewModel+NodeSection.swift
//  Fabric Editor
//

import Foundation
import Fabric

extension NodeRegistryViewModel
{
    /// One section of the list: the visible nodes of one node type.
    struct NodeSection: Identifiable
    {
        let nodeType: Node.NodeType
        let nodes: [NodeClassWrapper]

        var id: Node.NodeType { self.nodeType }
    }
}
