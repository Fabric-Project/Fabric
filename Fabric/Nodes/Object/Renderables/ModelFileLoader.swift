//
//  ModelFileLoader.swift
//  Fabric
//
//  Created by Toby Harris on 10/13/26.
//

import Foundation
import Satin
import MetalKit
import ModelIO
import simd

/// Loads the model file a node's File Path port names, for Model Mesh and
/// Instanced Model Mesh, and holds why a file gave no model as the node's
/// status. The node owns the model it is handed.
final class ModelFileLoader
{
    enum Outcome
    {
        /// The file the node's model already came from.
        case unchanged
        /// The file's model: flattened when still; when animated, with its
        /// hierarchy and the animation that moves it. The file's root sits
        /// inside a Center & Fit object, which `setCenterAndFit(_:)` moves.
        case loaded(Object, animation: AssetAnimation?)
        /// No file is named, or the file gave no model. The error is the
        /// node's to throw; nil when there is none to throw.
        case noModel(throwing: FabricError?)
    }

    /// Why the named file gave no model; nil once one loads or none is named.
    /// An error's message is the one the node throws.
    private(set) var status: NodeStatus?

    /// Whether the model's meshes are InstancedMeshes, for Instanced Model Mesh.
    private let instanced: Bool

    private var textureLoader: MTKTextureLoader?

    /// The file the node's model came from. Nil after a failure, so naming
    /// the same file again retries the load.
    private var loadedURL: URL?
    /// Whether the loaded model's static meshes were merged.
    private var loadedMergesMeshes = false

    /// Between the model the node places and the file's root: moves and scales the file to
    /// `fitMatrix` when Center & Fit is on, and leaves it as authored otherwise.
    private var fit: Object?
    /// Centres the file's bounds, as loaded, on the origin and scales its largest side to 1 unit.
    private var fitMatrix = matrix_identity_float4x4

    /// Centres the model on the origin and scales its largest side to 1 unit, or puts it back
    /// where the file has it.
    func setCenterAndFit(_ enabled: Bool)
    {
        fit?.localMatrix = enabled ? fitMatrix : matrix_identity_float4x4
    }

    /// The matrix that centres `bounds` on the origin with its largest side 1 unit; identity for
    /// empty or flat-to-a-point bounds.
    static func centerAndFitMatrix(for bounds: Bounds) -> simd_float4x4
    {
        let size = bounds.max - bounds.min
        guard size.x.isFinite, size.y.isFinite, size.z.isFinite else { return matrix_identity_float4x4 }
        let largest = simd_reduce_max(size)
        let scale: Float = largest > 0 ? 1 / largest : 1
        let centre = (bounds.min + bounds.max) / 2
        return simd_float4x4(columns: ([scale, 0, 0, 0],
                                       [0, scale, 0, 0],
                                       [0, 0, scale, 0],
                                       simd_float4(-centre * scale, 1)))
    }

    init(instanced: Bool = false)
    {
        self.instanced = instanced
    }

    /// `mergesMeshes` joins static meshes that draw alike, one material and placement, into one
    /// mesh each: fewer draws, the same pixels. A change of it loads the file again.
    func load(path: String?, mergesMeshes: Bool, for node: Node) -> Outcome
    {
        guard let path, path.isEmpty == false else
        {
            self.loadedURL = nil
            self.status = nil
            return .noModel(throwing: nil)
        }

        guard let url = URL(fileReference: path, relativeTo: node.graph?.fileReferenceBaseURL) else
        {
            return self.fail(.fileNotFound, message: "Model file path is invalid: \(path)")
        }

        guard self.loadedURL != url || self.loadedMergesMeshes != mergesMeshes else { return .unchanged }

        guard FileManager.default.fileExists(atPath: url.standardizedFileURL.path(percentEncoded: false)) else
        {
            return self.fail(.fileNotFound, message: "Model file not found: \(url.path)")
        }

        guard MDLAsset.canImportFileExtension(url.pathExtension) else
        {
            return self.fail(.failed, message: "Model files of type .\(url.pathExtension) cannot be imported: \(url.path)")
        }

        let textureLoader = self.textureLoader ?? MTKTextureLoader(device: node.context.device)
        self.textureLoader = textureLoader

        // An animated model keeps its hierarchy, since animated objects and skeleton
        // anchors move the meshes within it; a still one is flattened. Either is
        // empty when ModelIO could read nothing from the file.
        // Instanced, one merged mesh for the whole model: its instances are culled together anyway.
        // Otherwise Satin's grid, so culling can still skip parts out of view.
        let loadedAsset = self.instanced
            ? loadAnimatedAsset(url: url, context: node.context, textureLoader: textureLoader, instanced: true, mergeStaticMeshes: mergesMeshes, mergeCells: 1)
            : loadAnimatedAsset(url: url, context: node.context, textureLoader: textureLoader, mergeStaticMeshes: mergesMeshes)
        let root = loadedAsset.animation == nil ? Object.flatten(loadedAsset.root) : loadedAsset.root

        guard root.getChildren(true).contains(where: { $0 is Mesh }) else
        {
            self.loadedURL = nil
            self.status = .warning("No mesh found in model file: \(url.path)")
            return .noModel(throwing: nil)
        }

        // Measured as loaded, the animation at its start, with every instance of an instanced
        // model's meshes the one it was loaded with.
        let fit = Object(context: node.context, label: "Center & Fit", [root])
        let model = Object(context: node.context, label: root.label, [fit])
        self.fit = fit
        self.fitMatrix = model.worldBounds.map(Self.centerAndFitMatrix) ?? matrix_identity_float4x4

        self.loadedURL = url
        self.loadedMergesMeshes = mergesMeshes
        self.status = nil
        return .loaded(model, animation: loadedAsset.animation)
    }

    private func fail(_ kind: FabricErrorKind.Execution, message: String) -> Outcome
    {
        self.loadedURL = nil
        self.status = .error(message)
        return .noModel(throwing: FabricError(.execution(kind), severity: .recoverable, message: message))
    }
}
