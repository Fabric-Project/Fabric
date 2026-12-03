//
//  StreamTransformNode.swift
//  Fabric
//

import Foundation
import Satin

/// Applies a transform to each element of A on the GPU, as a position, direction or normal.
public final class StreamTransformNode: StreamOperandNode
{
    override public class var name: String { "Stream Transform" }
    override public class var nodeDescription: String { "Applies Transform to each element of A on the GPU. Position moves, rotates and scales a point; Direction leaves out translation; Normal uses the inverse transpose and keeps unit length, a degenerate transform giving zero. A Vector3 Position has no perspective divide. A Vector4 Position multiplies the whole vector and keeps the resulting w, undivided; Direction and Normal transform its xyz and keep its w. The mode is a parameter; Transform is a value or a stream, chosen in Settings; a one-element stream applies to every element." }

    override public class var strategyOptions: [any NodeStrategyOption] { [PortType.Vector3, PortType.Vector4] }

    public static let position = "Position"
    public static let direction = "Direction"
    public static let normal = "Normal"

    override public class var operations: [String] { [position, direction, normal] }
    override public class var operationLabel: String { "Mode" }
    override public class var operationDescription: String { "Whether each element is a position, a direction or a normal" }

    override public var primaryDescription: String { "The vectors to transform, one Result element per element" }
    override public var resultDescription: String { "Each element of A transformed" }

    override public func operands(for strategy: PortType) -> [StreamOperand]
    {
        [StreamOperand(key: "transformMatrix", name: "Transform", valueType: .Transform, description: "The transform applied to each element")]
    }

    /// The cofactor matrix is the inverse transpose times the determinant; its sign keeps the
    /// normal facing out through a mirroring transform.
    override public func kernelHelpers(for strategy: PortType) -> String
    {
        """
        inline float3 fabricTransformNormal(float4x4 transformMatrix, float3 normal) {
            const float3 column0 = transformMatrix[0].xyz;
            const float3 column1 = transformMatrix[1].xyz;
            const float3 column2 = transformMatrix[2].xyz;
            const float3 cofactor0 = cross(column1, column2);
            const float3 cofactor1 = cross(column2, column0);
            const float3 cofactor2 = cross(column0, column1);
            const float determinant = dot(column0, cofactor0);
            const float3 transformed = (cofactor0 * normal.x + cofactor1 * normal.y + cofactor2 * normal.z) * sign(determinant);
            const float transformedLength = length(transformed);
            return transformedLength > 0.0 && isfinite(transformedLength) ? transformed / transformedLength : float3(0.0);
        }
        """
    }

    override public func kernelBody(for strategy: PortType, operation: String) -> String
    {
        let isVector4 = strategy == .Vector4
        switch operation
        {
        case Self.direction:
            return isVector4 ? "    value = float4((transformMatrix * float4(a.xyz, 0.0)).xyz, a.w);"
                             : "    value = (transformMatrix * float4(a, 0.0)).xyz;"
        case Self.normal:
            return isVector4 ? "    value = float4(fabricTransformNormal(transformMatrix, a.xyz), a.w);"
                             : "    value = fabricTransformNormal(transformMatrix, a);"
        default:
            // Vector3: affine, w = 1 in, no perspective divide out. Vector4: homogeneous, w kept.
            return isVector4 ? "    value = transformMatrix * a;"
                             : "    value = (transformMatrix * float4(a, 1.0)).xyz;"
        }
    }
}
