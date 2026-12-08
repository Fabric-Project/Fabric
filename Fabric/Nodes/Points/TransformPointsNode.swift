//
//  TransformPointsNode.swift
//  Fabric
//

import Foundation
import Satin
import Metal
import simd

#if SWIFT_PACKAGE
import SatinCore
#endif

/// Moves points by a transform on the GPU. Each attribute is moved as its name's `transformKind`
/// says (positions as points, normals, tangents, rotations, scales) and published new; every other
/// attribute is shared with the input as it is.
public final class TransformPointsNode: BaseGPUPointsNode
{
    override public class var name: String { "Points Transform" }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String { "Moves points by a transform on the GPU. Positions and previous positions move as points; normals use the inverse transpose; tangents and bitangents turn and keep unit length; rotations turn by the transform's rotation; scales multiply by its scale along each axis. Each is published new; every other attribute is shared with the input." }

    override public class func registerPorts(context: Context) -> [(name: String, port: Port)]
    {
        super.registerPorts(context: context) + [
            ("inputPoints", NodePort<Satin.Points>(name: "Points", kind: .Inlet, description: "The points to move")),
            ("inputTransform", PortType.Transform.makeFreshPort(name: "Transform", kind: .Inlet, description: "The transform applied to every point")),
            ("outputPoints", NodePort<Satin.Points>(name: "Points", kind: .Outlet, description: "The moved points")),
        ]
    }

    public var inputPoints: NodePort<Satin.Points> { port(named: "inputPoints") }
    public var inputTransform: NodePort<simd_float4x4> { port(named: "inputTransform") }

    override public var kernelSource: String { Self.transformKernelSource }
    override public var kernelFunctionName: String { "transformPointsKernel" }

    override public func inputsChanged() -> Bool { inputPoints.valueDidChange || inputTransform.valueDidChange }

    override public func publish(pipeline: MTLComputePipelineState, executionInfo: GraphExecutionInfo,
                                 commandBuffer: MTLCommandBuffer) throws -> Satin.Points?
    {
        guard let points = inputPoints.value else { return nil }
        return try transformed(points, by: inputTransform.value ?? matrix_identity_float4x4, pipeline: pipeline, commandBuffer: commandBuffer)
    }

    private func transformed(_ points: Satin.Points, by transform: simd_float4x4, pipeline: MTLComputePipelineState,
                             commandBuffer: MTLCommandBuffer) throws -> Satin.Points
    {
        let parts = TransformParts(transform)
        var attributes: [(AttributeName, PublishedAttribute)] = []
        for (key, attribute) in points.attributes
        {
            if key.transformKind == .none
            {
                attributes.append((key, attribute))
            }
            else
            {
                attributes.append((key, try transformed(attribute, named: key, by: parts, pipeline: pipeline, commandBuffer: commandBuffer)))
            }
        }

        return try Satin.Points(attributes: attributes, bounds: points.bounds.map { transformBounds($0, transform) }, drawArguments: points.drawArguments)
    }

    /// The transform, and the rotation and per-axis scale an orientation and a scale take from it.
    private struct TransformParts
    {
        let matrix: simd_float4x4
        let rotation: simd_quatf
        let axisScale: simd_float3

        init(_ matrix: simd_float4x4)
        {
            self.matrix = matrix
            let axes = [simd_make_float3(matrix.columns.0), simd_make_float3(matrix.columns.1), simd_make_float3(matrix.columns.2)]
            let lengths = axes.map { simd_length($0) }
            axisScale = simd_float3(lengths[0], lengths[1], lengths[2])
            guard lengths.allSatisfy({ $0 > 0 && $0.isFinite }) else
            {
                // A singular transform has no rotation to give.
                rotation = simd_quatf(ix: 0, iy: 0, iz: 0, r: 1)
                return
            }
            var basis = simd_float3x3(axes[0] / lengths[0], axes[1] / lengths[1], axes[2] / lengths[2])
            // A mirror is no rotation: turn by the rest of it, leaving the quaternion unflipped.
            if simd_determinant(basis) < 0 { basis.columns.2 = -basis.columns.2 }
            rotation = simd_normalize(simd_quatf(basis))
        }
    }

    private struct TransformPointsUniforms
    {
        var matrix: simd_float4x4
        var rotation: simd_float4
        var axisScale: simd_float4
        var count: UInt32
        var byteStride: UInt32
        var byteOffset: UInt32
        var kind: UInt32
        var components: UInt32
        var isHalf: UInt32
    }

    /// The kernel's code for a kind; `.none` is never moved.
    private static func kernelCode(for kind: AttributeTransformKind) -> UInt32
    {
        switch kind
        {
        case .point: return 0
        case .normal: return 1
        case .tangent: return 2
        case .orientation: return 3
        case .scale: return 4
        case .none: return 0
        }
    }

    /// A new float32 attribute of `attribute` moved as `name`'s transform kind says, padded to 16 bytes.
    private func transformed(_ attribute: PublishedAttribute, named name: AttributeName, by parts: TransformParts,
                             pipeline: MTLComputePipelineState, commandBuffer: MTLCommandBuffer) throws -> PublishedAttribute
    {
        let kind = name.transformKind
        let layout = attribute.layout
        let scalarSize = layout.scalar == .float16 ? 2 : 4
        let isFloat = layout.scalar == .float32 || layout.scalar == .float16
        let neededComponents = kind == .orientation ? 4 : 3
        guard isFloat, layout.components >= neededComponents, layout.byteStride % scalarSize == 0, layout.byteOffset % scalarSize == 0 else
        {
            throw FabricError(.execution(.failed), severity: .recoverable,
                              message: "Points Transform can't move these points' \(name) attribute: it needs \(neededComponents == 4 ? "four" : "three or four") float32 or float16 components.")
        }

        // A tangent keeps its handedness and an orientation is a whole quaternion; the rest are three.
        let outputComponents: Int
        switch kind
        {
        case .tangent: outputComponents = min(layout.components, 4)
        case .orientation: outputComponents = 4
        default: outputComponents = 3
        }

        let count = attribute.count
        let outputStride = MemoryLayout<simd_float4>.stride
        let output = try context.gpuAllocator.makeBuffer(length: max(count, 1) * outputStride, memoryClass: .gpuOnly, label: "Transformed Points")
        if count > 0
        {
            // A fresh buffer holds nothing until the kernel runs, so with no encoder nothing is published.
            guard let encoder = commandBuffer.makeComputeCommandEncoder() else
            {
                throw FabricError(.execution(.gpu), severity: .recoverable, message: "Unable to encode Points Transform")
            }
            var uniforms = TransformPointsUniforms(matrix: parts.matrix,
                                                   rotation: parts.rotation.vector,
                                                   axisScale: simd_float4(parts.axisScale, 0),
                                                   count: UInt32(count),
                                                   byteStride: UInt32(layout.byteStride),
                                                   byteOffset: UInt32(layout.byteOffset),
                                                   kind: Self.kernelCode(for: kind),
                                                   components: UInt32(min(layout.components, 4)),
                                                   isHalf: layout.scalar == .float16 ? 1 : 0)
            encoder.label = "Points Transform"
            encoder.setBuffer(attribute.buffer, offset: 0, index: 0)
            encoder.setBuffer(output, offset: 0, index: 1)
            encoder.setBytes(&uniforms, length: MemoryLayout<TransformPointsUniforms>.stride, index: 2)
            Self.dispatchPerPoint(encoder, pipeline: pipeline, count: count)
            encoder.endEncoding()
        }
        return PublishedAttribute(adopting: output,
                                  layout: AttributeLayout(scalar: .float32, components: outputComponents, byteOffset: 0, byteStride: outputStride),
                                  count: count)
    }

    private static let transformKernelSource = """
    #include <metal_stdlib>
    using namespace metal;

    \(StreamOperationKernel.normalTransformHelper)

    struct TransformPointsUniforms {
        float4x4 matrix;
        float4 rotation;
        float4 axisScale;
        uint count;
        uint byteStride;
        uint byteOffset;
        uint kind;
        uint components;
        uint isHalf;
    };

    /// Element `id`'s components as floats; those it doesn't have read 0, and w 1.
    inline float4 transformPointsRead(device const uchar *source, constant TransformPointsUniforms &uniforms, uint id) {
        device const uchar *element = source + uniforms.byteOffset + id * uniforms.byteStride;
        float4 value = float4(0.0, 0.0, 0.0, 1.0);
        for (uint component = 0; component < uniforms.components; component++) {
            value[component] = uniforms.isHalf != 0 ? float(((device const half *)element)[component])
                                                    : ((device const float *)element)[component];
        }
        return value;
    }

    /// The quaternion that turns by b, then by a.
    inline float4 transformPointsMultiply(float4 a, float4 b) {
        return float4(a.w * b.xyz + b.w * a.xyz + cross(a.xyz, b.xyz), a.w * b.w - dot(a.xyz, b.xyz));
    }

    kernel void transformPointsKernel(device const uchar *source [[buffer(0)]],
                                      device float4 *destination [[buffer(1)]],
                                      constant TransformPointsUniforms &uniforms [[buffer(2)]],
                                      uint id [[thread_position_in_grid]]) {
        if (id >= uniforms.count) { return; }
        const float4 value = transformPointsRead(source, uniforms, id);
        switch (uniforms.kind) {
            case 1: // normal
                destination[id] = float4(fabricTransformNormal(uniforms.matrix, value.xyz), 0.0);
                break;
            case 2: { // tangent: unit length, handedness kept
                const float3 direction = (uniforms.matrix * float4(value.xyz, 0.0)).xyz;
                const float directionLength = length(direction);
                const float3 unit = directionLength > 0.0 && isfinite(directionLength) ? direction / directionLength : float3(0.0);
                destination[id] = float4(unit, value.w);
                break;
            }
            case 3: { // orientation: unit quaternion
                const float4 turned = transformPointsMultiply(uniforms.rotation, value);
                const float turnedLength = length(turned);
                destination[id] = turnedLength > 0.0 && isfinite(turnedLength) ? turned / turnedLength : float4(0.0, 0.0, 0.0, 1.0);
                break;
            }
            case 4: // scale
                destination[id] = float4(value.xyz * uniforms.axisScale.xyz, 0.0);
                break;
            default: // point
                destination[id] = float4((uniforms.matrix * float4(value.xyz, 1.0)).xyz, 1.0);
                break;
        }
    }
    """
}
