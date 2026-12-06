//
//  NodeRegistry.swift
//  Fabric
//
//  Created by Anton Marini on 4/26/25.
//

import Foundation
import Satin
import UniformTypeIdentifiers

public class NodeRegistry
{
    private static let sharedResult = Result { try NodeRegistry() }

    public static var shared: NodeRegistry
    {
        get throws
        {
            try sharedResult.get()
        }
    }

    /// The node lists are what the plugins registered, which is settled by the
    /// time the plugins have loaded: computed once here, read as plain arrays.
    init() throws
    {
        try PluginLoader.shared.loadAllPlugins()

        let availableNodes = PluginLoader.shared.pluginNodeWrappers
        self.availableNodes = availableNodes
        self.subgraphNodes = availableNodes.filter { $0.subgraphClass != nil }
        self.nodeBrowserPluginSectionNames = PluginLoader.shared.loadedPlugins.compactMapValues { plugin in
            plugin.showsNodeBrowserSection ? plugin.displayName : nil
        }
        self.allSupportedDropTypes = Self.nodeFileLoadingClasses.flatMap { $0.supportedContentTypes }
    }

    public func nodeClass(pluginID: String, nodeID: String) -> (Node.Type)?
    {
        if let legacyClass = Self.legacyNodeClassLookup[PluginQualifiedNodeID(pluginID: pluginID, nodeID: nodeID)]
        {
            return legacyClass
        }

        return PluginLoader.shared.nodeClass(pluginID: pluginID, nodeID: nodeID)
    }

    /// Prefer the most specific supported type. Registration order breaks ties,
    /// so a broad type cannot steal a drop from a more specific file loader.
    public func dropTargetNodeClass(for contentType: UTType) -> (any NodeFileLoadingProtocol.Type)?
    {
        var selectedNodeClass: (any NodeFileLoadingProtocol.Type)?
        var selectedContentType: UTType?

        for dropNodeClass in Self.nodeFileLoadingClasses
        {
            for supportedType in dropNodeClass.supportedContentTypes where contentType.conforms(to: supportedType)
            {
                if let selectedContentType,
                   !supportedType.conforms(to: selectedContentType) || supportedType == selectedContentType
                {
                    continue
                }
                selectedNodeClass = dropNodeClass
                selectedContentType = supportedType
            }
        }

        return selectedNodeClass
    }

    /// All UTTypes accepted by drop-target nodes, for use with drop destination handlers.
    public let allSupportedDropTypes: [UTType]

    /// Every registered node.
    public let availableNodes: [NodeClassWrapper]

    /// Display names keyed by bundle ID for plugins that opted into a browser section.
    let nodeBrowserPluginSectionNames: [String: String]

    /// The registered node classes that are a kind of subgraph, in
    /// registration order: the core kinds and any a plugin adds. For choices
    /// such as Embed Selection In.
    public let subgraphNodes: [NodeClassWrapper]

    public var pluginLoadErrors: [PluginLoadError]
    {
        return PluginLoader.shared.loadErrors
    }

    private static var nodeFileLoadingClasses: [(any NodeFileLoadingProtocol.Type)]
    {
        PluginLoader.shared.pluginNodeWrappers.compactMap { wrapper in
            wrapper.nodeClass as? any NodeFileLoadingProtocol.Type
        }
    }

    public func qualifiedNodeID(for nodeClass: Node.Type) -> PluginQualifiedNodeID?
    {
        PluginLoader.shared.qualifiedNodeID(for: nodeClass)
    }

    public func validatePluginRequirements(_ requirements: [PluginRequirement]) throws
    {
        for requirement in requirements
        {
            guard let pluginInfo = PluginLoader.shared.loadedPlugins[requirement.id] else
            {
                throw FabricError(.loading(.pluginNotFound),
                                  severity: .fatal,
                                  message: "Required plugin '\(requirement.id)' is not loaded")
            }

            guard Self.version(pluginInfo.version, isAtLeast: requirement.version) else
            {
                throw FabricError(.loading(.pluginLoadFailed),
                                  severity: .fatal,
                                  message: "Required plugin '\(requirement.id)' needs version \(requirement.version ?? ""), but loaded version is \(pluginInfo.version ?? "unknown")")
            }
        }
    }

    // The first lookup can happen concurrently on multiple render queues.
    private static let legacyNodeClassLookup: [PluginQualifiedNodeID: Node.Type] = {
        var result: [PluginQualifiedNodeID: Node.Type] = [:]

        func registerCoreAlias(_ nodeID: String, _ nodeClass: Node.Type)
        {
            result[PluginQualifiedNodeID(pluginID: PluginLoader.coreNodesPluginID, nodeID: nodeID)] = nodeClass
        }

        // Legacy class-name aliases: old saved graphs used SatinGeometry in generic type params.
        // Both module-qualified and bare forms are covered since Swift's output can vary.
        registerCoreAlias("PassThroughNode<SatinGeometry>", PassThroughNode<Geometry>.self)
        registerCoreAlias("PassThroughNode<Satin.SatinGeometry>", PassThroughNode<Geometry>.self)

        // Structural array nodes were previously generic; old docs decode to type-agnostic versions.
        //
        // These suffixes must be spelled the way a *document* spells them, which is
        // `String(describing:)` of the generic parameter — and that prints the
        // underlying type, not the source alias. `simd_float2/3/4` are typealiases
        // for `SIMD2/3/4<Float>`, so a saved graph reads `ArrayCountNode<SIMD3<Float>>`
        // and never `ArrayCountNode<simd_float3>`. `simd_float4x4` is a struct in its
        // own right, so it is spelled as written.
        let agnosticSuffixes = [
            "Bool",
            "Int",
            "Float",
            "String",
            "SIMD2<Float>",
            "SIMD3<Float>",
            "SIMD4<Float>",
            "simd_float4x4",
            "FabricImage",
        ]

        for suffix in agnosticSuffixes
        {
            registerCoreAlias("ArrayQueueNode<\(suffix)>", ArrayQueueNode.self)
            registerCoreAlias("ArrayFirstValueNode<\(suffix)>", ArrayFirstValueNode.self)
            registerCoreAlias("ArrayLastValueNode<\(suffix)>", ArrayLastValueNode.self)
            registerCoreAlias("ArrayIndexValueNode<\(suffix)>", ArrayIndexValueNode.self)
            registerCoreAlias("ArrayCountNode<\(suffix)>", ArrayCountNode.self)
            registerCoreAlias("ArrayAppendNode<\(suffix)>", ArrayAppendNode.self)
            registerCoreAlias("ArrayReplaceValueAtIndexNode<\(suffix)>", ArrayReplaceValueAtIndexNode.self)
            registerCoreAlias("ArraySplitAtIndexNode<\(suffix)>", ArraySplitAtIndexNode.self)
        }

        // Vector compose/decompose nodes were previously generic; old docs map to consolidated versions.
        let vectorSuffixes = ["SIMD2<Float>", "SIMD3<Float>", "SIMD4<Float>"]

        for suffix in vectorSuffixes
        {
            registerCoreAlias("ComposeVectorNode<\(suffix)>", ComposeVectorNode.self)
            registerCoreAlias("DecomposeVectorNode<\(suffix)>", DecomposeVectorNode.self)
            registerCoreAlias("ComposeVectorArrayNode<\(suffix)>", ComposeVectorArrayNode.self)
            registerCoreAlias("DecomposeVectorArrayNode<\(suffix)>", DecomposeVectorArrayNode.self)
        }

        return result
    }()

    private static func version(_ loadedVersion: String?, isAtLeast requiredVersion: String?) -> Bool
    {
        guard let requiredVersion else { return true }
        guard let loadedVersion else { return false }

        let loadedComponents = loadedVersion.split(separator: ".").map { Int(String($0)) ?? 0 }
        let requiredComponents = requiredVersion.split(separator: ".").map { Int(String($0)) ?? 0 }
        let count = max(loadedComponents.count, requiredComponents.count)

        for index in 0..<count
        {
            let loaded = index < loadedComponents.count ? loadedComponents[index] : 0
            let required = index < requiredComponents.count ? requiredComponents[index] : 0

            if loaded > required { return true }
            if loaded < required { return false }
        }

        return true
    }
}
