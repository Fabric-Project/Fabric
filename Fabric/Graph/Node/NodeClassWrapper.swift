//
//  ClassWrapper.swift
//  v
//
//  Created by Anton Marini on 4/28/24.
//

import Foundation
import Satin
import UniformTypeIdentifiers
import CoreTransferable

public struct NodeClassWrapper: Identifiable
{
    public let id = UUID()
    public let nodeClass:Node.Type
    public let nodeType:Node.NodeType
    public var fileURL:URL? = nil
    public var nodeName:String
    public var nodeDescription:String
    /// The plugin that registered the node: `FabricCoreNodesPlugin.pluginID`
    /// for Fabric's built-in nodes, the bundle's identifier otherwise.
    public var pluginBundleID:String

    /// Initialise with an explicit description (e.g. parsed from a shader file).
    public init(nodeClass: Node.Type, nodeType:Node.NodeType? = nil, fileURL:URL? = nil, nodeName:String? = nil, nodeDescription:String, pluginBundleID:String)
    {
        self.nodeClass = nodeClass
        self.nodeType = nodeType ?? nodeClass.nodeType
        self.fileURL = fileURL
        self.nodeName = nodeName ?? nodeClass.name
        self.nodeDescription = nodeDescription
        self.pluginBundleID = pluginBundleID
    }

    public init(nodeClass: Node.Type, nodeType:Node.NodeType? = nil, fileURL:URL? = nil, nodeName:String? = nil, pluginBundleID:String)
    {
        self.nodeClass = nodeClass
        self.nodeType = nodeType ?? nodeClass.nodeType
        self.fileURL = fileURL
        self.nodeName = nodeName ?? nodeClass.name
        self.nodeDescription = nodeClass.nodeDescription
        self.pluginBundleID = pluginBundleID
    }
    
    /// True for nodes from a plugin bundle; false for Fabric's built-in nodes.
    public var isThirdParty: Bool
    {
        self.pluginBundleID != PluginLoader.coreNodesPluginID
    }

    /// The node class as a subgraph kind, if it is one.
    public var subgraphClass:SubgraphNode.Type?
    {
        self.nodeClass as? SubgraphNode.Type
    }

    public func initializeNode(context:Context) throws -> Node
    {
        if let nodeClassFile = self.nodeClass as? (any NodeFileLoadingProtocol.Type),
           let fileURL = self.fileURL
        {
            return try nodeClassFile.init(context:context, fileURL: fileURL)
        }
        
        return try self.nodeClass.initWithContext(context: context)
    }
}

/// Drag-and-drop payload for node registry items.
public struct NodeRegistryDragData: Codable, Transferable
{
    public let wrapperID: UUID

    // Spelled out: a memberwise initialiser is internal, and the editor
    // builds these from outside the framework.
    public init(wrapperID: UUID)
    {
        self.wrapperID = wrapperID
    }

    public static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .nodeRegistryItem)
    }
}

extension UTType
{
    /// The host app's Info.plist must declare this identifier under UTExportedTypeDeclarations
    /// (conforming to public.data) or drag-and-drop will be silently rejected at runtime.
    public static var nodeRegistryItem: UTType { UTType(exportedAs: "info.vade.fabric.node-registry-item") }
}
