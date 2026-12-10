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
        public let ports: Ports
    }

    /// Where the Help tab's port lists come from.
    public enum Ports: Equatable
    {
        /// A canvas node's own ports, as they were when it was selected.
        case instance(inputs: [PortSummary], outputs: [PortSummary])

        /// A registry entry's class. The inspector reads the ports it declares
        /// on demand: those only, not ports a node adds once it exists.
        case declared(by: Node.Type)

        public static func == (lhs: Ports, rhs: Ports) -> Bool
        {
            switch (lhs, rhs)
            {
            case let (.instance(lhsInputs, lhsOutputs), .instance(rhsInputs, rhsOutputs)):
                return lhsInputs == rhsInputs && lhsOutputs == rhsOutputs

            case let (.declared(lhsNodeClass), .declared(rhsNodeClass)):
                return lhsNodeClass == rhsNodeClass

            default:
                return false
            }
        }
    }
}
