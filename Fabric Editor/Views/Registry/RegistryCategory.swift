//
//  RegistryCategory.swift
//  Fabric Editor
//

import Foundation
import Fabric

/// A top-level tab of the node registry sidebar: which nodes it lists, and the
/// toggles its second row offers to narrow them.
///
/// The type categories list nodes by their node type. Plugins lists every node
/// from a plugin bundle, whatever its type, and toggles by plugin. Every
/// category sections its list by node type.
enum RegistryCategory: CaseIterable, Hashable
{
    case all
    case sceneGraph // Renderer, Object, Camera, Light, Mesh
    case mesh
    case image // Texture / Shader
    case parameter
    case plugins
    case utility

    var title: String
    {
        switch self
        {
        case .all: return "All"
        case .sceneGraph: return "Scene Graph"
        case .mesh: return "Mesh"
        case .image: return "Image"
        case .parameter: return "Parameter"
        case .utility: return "Utility"
        case .plugins: return "Plugins"
        }
    }

    var systemImage: String
    {
        switch self
        {
        case .all: return "circle.dotted.circle"
        case .sceneGraph: return "globe"
        case .mesh: return "cube"
        case .image: return "camera.filters"
        case .parameter: return "beziercurve"
        case .plugins: return "puzzlepiece.extension"
        case .utility: return "gear"
        }
    }

    /// The node types the category lists, in section order.
    var nodeTypes: [Node.NodeType]
    {
        switch self
        {
        case .all, .plugins: return Node.NodeType.allCases
        case .sceneGraph: return  Node.NodeType.ObjectType.nodeTypes() + Node.NodeType.GraphType.nodeTypes()
        case .mesh: return [.Geometery, .Points, .Streams, .Material]
        case .image: return Node.NodeType.ImageType.nodeTypes()
        case .parameter: return Node.NodeType.ParameterType.nodeTypes()
        case .utility: return [.GraphUtility, .Debug]
        }
    }

    /// Whether the category lists the node at all, before its toggles.
    func includes(_ nodeWrapper: NodeClassWrapper) -> Bool
    {
        switch self
        {
        case .all: return true
        case .plugins: return nodeWrapper.isThirdParty
        default: return self.nodeTypes.contains(nodeWrapper.nodeType)
        }
    }

    /// The second row's toggles: a node type each for a type category, a
    /// plugin each, by display name, for Plugins.
    func toggles(for availableNodes: [NodeClassWrapper]) -> [RegistryToggle]
    {
        switch self
        {
        case .plugins:
            var pluginIDs: [String] = []
            for nodeWrapper in availableNodes where nodeWrapper.isThirdParty && !pluginIDs.contains(nodeWrapper.pluginBundleID)
            {
                pluginIDs.append(nodeWrapper.pluginBundleID)
            }

            return pluginIDs
                .map { RegistryToggle.plugin(id: $0) }
                .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }

        default:
            return self.nodeTypes.map { RegistryToggle.nodeType($0) }
        }
    }
}
