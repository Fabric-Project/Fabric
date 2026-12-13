//
//  GaussianSplatMaterialNode.swift
//  Fabric
//

import Foundation
import Metal
import Satin
import simd

/// Renders splat Points (from Gaussian Splat Loader, optionally sorted by Points Sort) as 3D Gaussians, with
/// view-dependent color from the Points' own spherical harmonics (`sh`). Draw the Points through
/// Geometry Compose (primitive Point) for point sprites, or through Splat Geometry for instanced
/// quads with no size cap. The material draws in the Points' order when Splat Geometry gave them one from an Order.
public final class GaussianSplatMaterialNode: BaseMaterialNode
{
    override public class var name: String { "Gaussian Splat Material" }
    override public class var nodeDescription: String
    {
        "Renders splat Points as 3D Gaussians, with view-dependent color from their spherical harmonics. Draws back to front when sorted by Points Sort: wire its Order into Splat Geometry's Order, or into Geometry Compose's Connectivity (Point)."
    }

    override public var material: GaussianSplatMaterial { _material }

    private let _material: GaussianSplatMaterial

    private static func makeMaterial(context: Context) -> GaussianSplatMaterial
    {
        let material = GaussianSplatMaterial(context: context)
        // The shader's parameters exist before ports are made or restored.
        material.setupShader()
        return material
    }

    public required init(context: Context)
    {
        _material = Self.makeMaterial(context: context)
        super.init(context: context)
        addMaterialParameterPorts()
        refreshOnMaterialStatusChange()

        // Splats blend over each other and don't write depth or take light.
        inputBlending.value = "Alpha"
        inputWriteDepth.value = false
        inputReceivesLighting.value = false
    }

    public required init(from decoder: any Decoder) throws
    {
        guard let context = decoder.context?.documentContext as? Context else
        {
            throw FabricError(.loading(.resourceNotFound), severity: .fatal, message: "Gaussian Splat Material decoded without a context")
        }
        _material = Self.makeMaterial(context: context)
        try super.init(from: decoder)
        addMaterialParameterPorts()
        refreshOnMaterialStatusChange()
    }

    /// The material reports its status on a draw; the editor shows it from here.
    private func refreshOnMaterialStatusChange()
    {
        _material.statusDidChange = { [weak self] in self?.invalidatePresentation() }
    }

    /// One port per shader control, wrapping the material's own parameter; the per-frame values
    /// the material writes have no control and get no port.
    private func addMaterialParameterPorts()
    {
        let inheritedPorts = ports.filter { $0.parameter != nil || $0.kind == .Outlet }
        for parameter in material.parameters.params where parameter.controlType != .none
        {
            if let port = PortType.port(for: parameter)
            {
                addDynamicPort(port)
            }
        }
        reorderPorts(ports.filter { port in !inheritedPorts.contains(where: { $0.id == port.id }) } + inheritedPorts)
    }

    override public func deriveStatuses() -> [NodeStatus]
    {
        material.status.map { [NodeStatus.warning($0)] } ?? []
    }
}
