//
//  RegistryToggle.swift
//  Fabric Editor
//

import Foundation
import Fabric

/// One toggle of the registry's second row. At most one is on: with none on,
/// the category lists all its nodes; with one on, the nodes that match it.
enum RegistryToggle: Hashable
{
    case nodeType(Node.NodeType)
    case plugin(id: String)

    var title: String
    {
        switch self
        {
        case .nodeType(let nodeType):
            return nodeType.description
        case .plugin(let pluginID):
            return PluginLoader.shared.loadedPlugins[pluginID]?.displayName ?? pluginID
        }
    }

    var systemImage: String
    {
        switch self
        {
        case .nodeType(let nodeType):
            return nodeType.imageName()
        case .plugin:
            return "puzzlepiece.extension"
        }
    }

    func matches(_ nodeWrapper: NodeClassWrapper) -> Bool
    {
        switch self
        {
        case .nodeType(let nodeType):
            return nodeWrapper.nodeType == nodeType
        case .plugin(let pluginID):
            return nodeWrapper.pluginBundleID == pluginID
        }
    }
}
