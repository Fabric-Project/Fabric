//
//  NodeHelpContext+Topic.swift
//  Fabric
//

import Foundation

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
    }
}
