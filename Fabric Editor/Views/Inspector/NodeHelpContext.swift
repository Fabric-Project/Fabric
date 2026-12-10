//
//  NodeHelpContext.swift
//  Fabric
//

import SwiftUI
import Fabric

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
                               nodeDescription: nodeWrapper.nodeDescription,
                               nodeType: nodeWrapper.nodeType,
                               executionMode: nodeWrapper.nodeClass.nodeExecutionMode,
                               timeMode: nodeWrapper.nodeClass.nodeTimeMode,
                               source: Self.source(pluginID: nodeWrapper.pluginBundleID,
                                                   fileURL: nodeWrapper.fileURL),
                               ports: .declared(by: nodeWrapper.nodeClass)))
    }

    /// The node selected on the canvas, or nil when none is.
    public func showCanvasNode(_ node: Node?)
    {
        guard let node else
        {
            self.updateTopic(nil)
            return
        }

        let nodeClass = type(of: node)
        let registryEntry = Self.registryEntry(for: node)
        let pluginID = registryEntry?.pluginBundleID
            ?? PluginLoader.shared.pluginID(for: nodeClass)
            ?? PluginLoader.coreNodesPluginID

        self.updateTopic(Topic(title: node.title,
                               subtitle: node.subtitle,
                               nodeDescription: registryEntry?.nodeDescription ?? nodeClass.nodeDescription,
                               nodeType: node.nodeType,
                               executionMode: node.nodeExecutionMode,
                               timeMode: node.nodeTimeMode,
                               source: Self.source(pluginID: pluginID,
                                                   fileURL: registryEntry?.fileURL),
                               ports: .instance(inputs: node.inputPorts().map(PortSummary.init(port:)),
                                                outputs: node.outputPorts().map(PortSummary.init(port:)))))
    }

    private func updateTopic(_ newTopic: Topic?)
    {
        if self.topic != newTopic
        {
            self.topic = newTopic
        }
    }

    /// The registry entry the node was made from. A shader-backed node shares
    /// its class with every other shader, and the entry made from its file
    /// carries the description parsed from that file, so the entry is matched
    /// on title as well as class.
    private static func registryEntry(for node: Node) -> NodeClassWrapper?
    {
        let nodeClass = type(of: node)

        let availableNodes = (try? NodeRegistry.shared.availableNodes) ?? []

        return availableNodes.first {
            $0.nodeClass == nodeClass && $0.nodeName == node.title
        }
    }

    private static func source(pluginID: String, fileURL: URL?) -> Source
    {
        let pluginInfo = PluginLoader.shared.loadedPlugins[pluginID]

        return Source(pluginID: pluginID,
                      pluginName: pluginInfo?.displayName ?? pluginID,
                      pluginVersion: pluginInfo?.version,
                      pluginAuthor: pluginInfo?.author,
                      fileName: fileURL?.lastPathComponent)
    }
}
