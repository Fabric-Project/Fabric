//
//  GaussianSplatMaterial.swift
//  Fabric
//

import Foundation
import Metal
import Satin
import simd

/// Draws Points laid out as `SplatPoints` as 3D Gaussian splats: projected to 2D Gaussians,
/// colored by their spherical harmonics toward the camera, and alpha blended in the order the
/// Points give: their order attribute (from Points Sort, by Splat Geometry) when they have one, else buffer order.
///
/// The material finds every attribute by name. Before each draw it reads the draw's attribute
/// locations (`DrawLayout.attributeLocations`) for position, color, scale, rotation and, when the
/// Points have them, sh and order, and writes their strides and SH's format to its uniforms. The
/// shader binds each by its name's buffer (`SATIN_BUFFER_SCALE` and so on), so it never assumes a
/// slot, and the attributes can be declared in any order.
public final class GaussianSplatMaterial: SourceMaterial
{
    /// Why the last draw couldn't draw splats, or why SH is ignored, if so.
    public private(set) var status: String?
    /// Called when `status` changes, on the draw that changed it. A node uses it to refresh what
    /// the editor shows.
    public var statusDidChange: (() -> Void)?

    private var appliedLayout: SplatVertexLayout?
    private var hasAppliedLayout = false

    public required init(context: Context)
    {
        super.init(context: context, pipelineURL: Self.shaderURL)
        label = "GaussianSplat"
        blending = .alpha
        depthWriteEnabled = false
        lighting = false
        castShadow = false
        receiveShadow = false
    }

    /// The layout uniforms are saved with the parameters, but describe whatever Points were drawn
    /// last: reset here, so a decoded material draws nothing until its first draw's layout is read.
    public required init(from decoder: Decoder) throws
    {
        try super.init(from: decoder)
        label = "GaussianSplat"
        set("Valid", 0)
        set("Sh Degree", 0)
    }

    /// A Gaussian Splat Material with the same parameters, not a plain SourceMaterial.
    override public func clone(context: Context) -> Material
    {
        let clone = GaussianSplatMaterial(context: context)
        cloneProperties(clone: clone)
        clone.blending = blending
        return clone
    }

    // MARK: - Shader source

    /// The shader in Fabric's resources, which Satin compiles with its own declarations added.
    static let shaderURL = Bundle.module.url(forResource: "GaussianSplat", withExtension: "metal", subdirectory: "Materials")!

    // MARK: - Draw

    override public func draw(in context: MaterialDrawContext) throws
    {
        if !context.isShadowPass
        {
            apply(SplatVertexLayout(locations: context.layout?.attributeLocations))
        }
        try super.draw(in: context)
    }

    /// Writes the layout to the uniforms, only when it changed: each write makes a new uniforms
    /// snapshot.
    private func apply(_ layout: SplatVertexLayout)
    {
        guard !hasAppliedLayout || layout != appliedLayout else { return }
        hasAppliedLayout = true
        appliedLayout = layout

        switch layout.splats
        {
        case .failure(let reason):
            set("Valid", 0)
            set("Sh Degree", 0)
            setStatus(reason.message)
        case .success(let strides):
            set("Valid", 1)
            set("Position Stride", strides.position)
            set("Color Stride", strides.color)
            set("Scale Stride", strides.scale)
            set("Rotation Stride", strides.rotation)
            switch layout.sh
            {
            case .success(let sh?):
                set("Sh Degree", sh.degree)
                set("Sh Half", sh.half ? 1 : 0)
                set("Sh Stride", sh.stride)
                setStatus(nil)
            case .success(nil):
                set("Sh Degree", 0)
                setStatus(nil)
            case .failure(let reason):
                set("Sh Degree", 0)
                setStatus(reason.message)
            }
        }
    }

    private func setStatus(_ newStatus: String?)
    {
        guard newStatus != status else { return }
        status = newStatus
        statusDidChange?()
    }
}

/// What the material needs to know about a draw's attributes, found by name: the strides of the
/// splat attributes it reads, and SH's degree, precision and record stride when the Points have it.
///
/// The shader reads each attribute from its own buffer, from the start of the binding, at its
/// stride, as every Points attribute is bound. So only that is accepted: float32 attributes at
/// offset 0, not interleaved geometry that merely has the right formats.
struct SplatVertexLayout: Equatable
{
    struct Strides: Equatable
    {
        let position: Int
        let color: Int
        let scale: Int
        let rotation: Int
    }

    struct SH: Equatable
    {
        let degree: Int
        let half: Bool
        /// Bytes from one splat's record to the next.
        let stride: Int
    }

    struct Reason: Error, Equatable
    {
        let message: String
    }

    let splats: Result<Strides, Reason>
    /// Nil when the Points have no SH, which draws view-independent color.
    let sh: Result<SH?, Reason>

    init(locations: ContiguousArray<AttributeLocation>?)
    {
        let locations = locations ?? []
        func location(_ name: AttributeName) -> AttributeLocation? { locations.first(where: { $0.key == name }) }

        /// The stride of `name`: float32 with `components`, alone in its buffer.
        func stride(_ name: AttributeName, components: Int) -> Int?
        {
            guard let location = location(name), location.byteOffset == 0, location.byteStride > 0, location.byteStride % 4 == 0,
                  location.scalar == .float32, location.components == components
            else { return nil }
            return location.byteStride
        }

        guard let position = stride(.position, components: 3),
              let color = stride(.color, components: 4),
              let scale = stride(SplatPoints.scaleKey, components: 3),
              let rotation = stride(SplatPoints.rotationKey, components: 4)
        else
        {
            splats = .failure(Reason(message: "The geometry isn't splats: it needs position (Vector 3), color (Vector 4), scale (Vector 3) and rotation (Vector 4), each float32 in its own buffer"))
            sh = .success(nil)
            return
        }
        splats = .success(Strides(position: position, color: color, scale: scale, rotation: rotation))

        guard let harmonics = location(SplatPoints.shKey) else
        {
            sh = .success(nil)
            return
        }
        let coefficients = harmonics.components / 3
        let degree = SplatScene.shDegree(forCoefficients: coefficients)
        let scalarSize = harmonics.scalar == .float16 ? 2 : 4
        guard harmonics.components % 3 == 0, degree > 0, SplatScene.shCoefficients(forDegree: degree) == coefficients,
              harmonics.scalar == .float16 || harmonics.scalar == .float32,
              harmonics.byteOffset == 0, harmonics.byteStride >= harmonics.components * scalarSize
        else
        {
            sh = .failure(Reason(message: "sh must hold 3, 8 or 15 RGB coefficients per splat, float16 or float32; it's ignored"))
            return
        }
        sh = .success(SH(degree: degree, half: harmonics.scalar == .float16, stride: harmonics.byteStride))
    }
}
