//
//  StreamTransformDecomposeNode.swift
//  Fabric
//

import Foundation
import Metal
import Satin
import simd

/// Takes a Transform stream apart on the GPU into position, rotation and scale streams: each
/// transform's last column, its axes' lengths, and the rotation left once they are divided out.
/// A transform made by Stream Transform Compose comes back as it was made; one with shear, or a negative
/// scale, has no exact position, rotation and scale, and comes back as the nearest.
public final class StreamTransformDecomposeNode: Node
{
    override public class var name: String { "Stream Transform Decompose" }
    override public class var nodeType: Node.NodeType { .Streams }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String { "Takes each transform apart on the GPU into its Position, its Rotation (a unit quaternion x y z w, as a Vector 4 stream) and its Scale along each axis, each a stream with the transforms' count. Transforms made by Stream Transform Compose come back as they were made; shear and negative scales have no exact parts, and come back as the nearest. Inverse of Stream Transform Compose." }

    override public class func registerPorts(context: Context) -> [(name: String, port: Port)]
    {
        super.registerPorts(context: context) + [
            ("inputTransforms", NodePort<GPUStream<simd_float4x4>>(name: "Transforms", kind: .Inlet, description: "The transforms to take apart")),
            ("outputPositions", NodePort<GPUStream<simd_float3>>(name: "Positions", kind: .Outlet, description: "Where each transform moves to")),
            ("outputRotations", NodePort<GPUStream<simd_float4>>(name: "Rotations", kind: .Outlet, description: "Each transform's rotation, a unit quaternion x y z w")),
            ("outputScales", NodePort<GPUStream<simd_float3>>(name: "Scales", kind: .Outlet, description: "Each transform's scale along each axis")),
        ]
    }

    public var inputTransforms: NodePort<GPUStream<simd_float4x4>> { port(named: "inputTransforms") }
    public var outputPositions: NodePort<GPUStream<simd_float3>> { port(named: "outputPositions") }
    public var outputRotations: NodePort<GPUStream<simd_float4>> { port(named: "outputRotations") }
    public var outputScales: NodePort<GPUStream<simd_float3>> { port(named: "outputScales") }

    private let positionKernel = StreamOperationKernel()
    private let rotationKernel = StreamOperationKernel()
    private let scaleKernel = StreamOperationKernel()
    private var kernelsChanged = true

    private struct DecomposeTransformsUniforms
    {
        var count: UInt32
        var reserved0: UInt32 = 0
        var reserved1: UInt32 = 0
        var reserved2: UInt32 = 0
    }

    override public func enableExecution(renderer: GraphRenderer) throws
    {
        positionKernel.compile(source: Self.source(outputType: .Vector3, body: "    value = fabricTransform[3].xyz;"), device: context.device)
        rotationKernel.compile(source: Self.source(outputType: .Vector4, body: "    value = fabricRotation(fabricTransform);"), device: context.device)
        scaleKernel.compile(source: Self.source(outputType: .Vector3, body: "    value = fabricScale(fabricTransform);"), device: context.device)
        kernelsChanged = true
        invalidatePresentation()
        try super.enableExecution(renderer: renderer)
    }

    override public func disableExecution(renderer: GraphRenderer) throws
    {
        positionKernel.release()
        rotationKernel.release()
        scaleKernel.release()
        try super.disableExecution(renderer: renderer)
    }

    override public func deriveStatuses() -> [NodeStatus]
    {
        [positionKernel.failure, rotationKernel.failure, scaleKernel.failure].compactMap { $0 }.prefix(1).map { NodeStatus.error($0) }
    }

    override public func execute(renderer: GraphRenderer,
                                 executionInfo: GraphExecutionInfo,
                                 renderPassDescriptor: MTLRenderPassDescriptor,
                                 commandBuffer: MTLCommandBuffer) throws
    {
        let kernelsJustChanged = kernelsChanged
        kernelsChanged = false
        guard kernelsJustChanged || inputTransforms.valueDidChange else { return }

        guard let count = inputTransforms.value?.count else
        {
            outputPositions.send(nil)
            outputRotations.send(nil)
            outputScales.send(nil)
            return
        }

        let inputs: [(any GPUStreamPort)?] = [inputTransforms]
        var uniforms = DecomposeTransformsUniforms(count: UInt32(count.capacity))
        try positionKernel.encode(uniforms: &uniforms, inputs: inputs, count: .init(count), outputType: .Vector3, output: outputPositions,
                                  label: "Stream Transform Decompose Positions", commandBuffer: commandBuffer, allocator: context.gpuAllocator)
        try rotationKernel.encode(uniforms: &uniforms, inputs: inputs, count: .init(count), outputType: .Vector4, output: outputRotations,
                                  label: "Stream Transform Decompose Rotations", commandBuffer: commandBuffer, allocator: context.gpuAllocator)
        try scaleKernel.encode(uniforms: &uniforms, inputs: inputs, count: .init(count), outputType: .Vector3, output: outputScales,
                               label: "Stream Transform Decompose Scales", commandBuffer: commandBuffer, allocator: context.gpuAllocator)
    }

    /// A kernel writing one part of each transform: `body` assigns `value` from `fabricTransform`.
    private static func source(outputType: PortType, body: String) -> String
    {
        StreamOperationKernel.source(
            inputs: [StreamKernelField(name: "transforms", elementType: .Transform)],
            uniforms: """
            struct StreamOperationUniforms {
                uint count;
                uint reserved0;
                uint reserved1;
                uint reserved2;
            };
            """,
            helpers: helpers,
            outputType: outputType,
            body: "    const float4x4 fabricTransform = inputs.transforms.read(id);\n" + body)
    }

    private static let helpers = """
    // Each axis's length: the scale along it.
    float3 fabricScale(float4x4 m) {
        return float3(length(m[0].xyz), length(m[1].xyz), length(m[2].xyz));
    }

    // The rotation left once the scale is divided out of the axes, as a unit quaternion x y z w.
    // c0, c1 and c2 are the rotation's columns: entry (row r, column c) is c<c>[r].
    float4 fabricRotation(float4x4 m) {
        const float3 s = fabricScale(m);
        const float3 c0 = s.x > 1e-8 ? m[0].xyz / s.x : float3(1.0, 0.0, 0.0);
        const float3 c1 = s.y > 1e-8 ? m[1].xyz / s.y : float3(0.0, 1.0, 0.0);
        const float3 c2 = s.z > 1e-8 ? m[2].xyz / s.z : float3(0.0, 0.0, 1.0);
        const float trace = c0.x + c1.y + c2.z;
        float4 q;
        if (trace > 0.0) {
            const float t = sqrt(trace + 1.0) * 2.0;
            q = float4((c1.z - c2.y) / t, (c2.x - c0.z) / t, (c0.y - c1.x) / t, 0.25 * t);
        } else if (c0.x > c1.y && c0.x > c2.z) {
            const float t = sqrt(1.0 + c0.x - c1.y - c2.z) * 2.0;
            q = float4(0.25 * t, (c1.x + c0.y) / t, (c2.x + c0.z) / t, (c1.z - c2.y) / t);
        } else if (c1.y > c2.z) {
            const float t = sqrt(1.0 + c1.y - c0.x - c2.z) * 2.0;
            q = float4((c1.x + c0.y) / t, 0.25 * t, (c2.y + c1.z) / t, (c2.x - c0.z) / t);
        } else {
            const float t = sqrt(1.0 + c2.z - c0.x - c1.y) * 2.0;
            q = float4((c2.x + c0.z) / t, (c2.y + c1.z) / t, 0.25 * t, (c0.y - c1.x) / t);
        }
        return normalize(q);
    }
    """
}
