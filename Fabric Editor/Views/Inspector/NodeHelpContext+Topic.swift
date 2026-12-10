//
//  NodeHelpContext+Topic.swift
//  Fabric
//

import Foundation
import Fabric

extension NodeHelpContext
{
    public struct Topic: Equatable
    {
        public let title: String
        public let subtitle: String?
        public let nodeDescription: String
        public let nodeType: Node.NodeType
        public let executionMode: Node.ExecutionMode
        public let timeMode: Node.TimeMode
        public let source: Source
        /// The instance's ports. Empty for a registry entry, which describes
        /// the node type rather than an instance.
        public let inputs: [PortSummary]
        public let outputs: [PortSummary]
    }
}
