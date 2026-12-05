//
//  NodeHelpContext.swift
//  Fabric
//

import SwiftUI

/// What the inspector's Help tab describes: the node last chosen in either
/// the registry sidebar or the canvas, whichever changed or took focus last.
///
/// The registry and the inspector each write their own selection here, so the
/// help follows the most recent one rather than whichever view holds focus
/// right now: adding a node hands focus to the canvas, and the help should not
/// go blank when it does.
///
/// The topic is a copy of the node's words, not the node, so a deleted node is
/// not kept alive by the help that described it.
@MainActor @Observable public final class NodeHelpContext
{
    public struct Topic: Equatable
    {
        public let title: String
        public let subtitle: String?
        public let nodeDescription: String
    }

    public private(set) var topic: Topic?

    public init() { }

    /// The registry entry selected in the sidebar, or nil when none is.
    public func showRegistryEntry(_ nodeWrapper: NodeClassWrapper?)
    {
        guard let nodeWrapper else
        {
            self.updateTopic(nil)
            return
        }

        self.updateTopic(Topic(title: nodeWrapper.nodeName,
                               subtitle: nil,
                               nodeDescription: nodeWrapper.nodeDescription))
    }

    /// The node selected on the canvas, or nil when none is.
    public func showCanvasNode(_ node: Node?)
    {
        guard let node else
        {
            self.updateTopic(nil)
            return
        }

        self.updateTopic(Topic(title: node.title,
                               subtitle: node.subtitle,
                               nodeDescription: Self.registeredDescription(for: node)))
    }

    private func updateTopic(_ newTopic: Topic?)
    {
        if self.topic != newTopic
        {
            self.topic = newTopic
        }
    }

    /// The description the registry lists the node under. A shader-backed node
    /// shares its class with every other shader, and the registry entry made
    /// from its file carries the description parsed from that file, so the entry
    /// is matched on title as well as class. The class's own description is the
    /// fallback.
    private static func registeredDescription(for node: Node) -> String
    {
        let nodeClass = type(of: node)

        let availableNodes = (try? NodeRegistry.shared.availableNodes) ?? []

        let registryEntry = availableNodes.first {
            $0.nodeClass == nodeClass && $0.nodeName == node.title
        }

        return registryEntry?.nodeDescription ?? nodeClass.nodeDescription
    }
}
