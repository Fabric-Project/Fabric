//
//  StreamTransformComposeNode.swift
//  Fabric
//

import Foundation
import Metal
import Satin
import simd

/// Builds a Transform stream on the GPU from position, rotation and scale streams: each transform
/// scales, then rotates, then moves, as Fabric's transforms do.
public final class StreamTransformComposeNode: Node
{
    override public class var name: String { "Stream Transform Compose" }
    override public class var nodeType: Node.NodeType { .Streams }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String { "Builds one transform per element on the GPU from Positions, Rotations (unit quaternions x y z w, as Vector 4 streams) and Scales: each scales, then rotates, then moves. An unwired input is none: no move, no rotation, a scale of 1. The longest input sets the count: a shorter one repeats its last element, a one-element one applies to every element, and an empty one gives its default, as an unwired one does. Inverse of Stream Transform Decompose." }

    override public class func registerPorts(context: Context) -> [(name: String, port: Port)]
    {
        super.registerPorts(context: context) + [
            ("inputPositions", NodePort<GPUStream<simd_float3>>(name: "Positions", kind: .Inlet, description: "Where each transform moves to")),
            ("inputRotations", NodePort<GPUStream<simd_float4>>(name: "Rotations", kind: .Inlet, description: "Each transform's rotation, a unit quaternion x y z w")),
            ("inputScales", NodePort<GPUStream<simd_float3>>(name: "Scales", kind: .Inlet, description: "Each transform's scale along each axis")),
            ("outputTransforms", NodePort<GPUStream<simd_float4x4>>(name: "Transforms", kind: .Outlet, description: "One transform per element")),
        ]
    }

    public var inputPositions: NodePort<GPUStream<simd_float3>> { port(named: "inputPositions") }
    public var inputRotations: NodePort<GPUStream<simd_float4>> { port(named: "inputRotations") }
    public var inputScales: NodePort<GPUStream<simd_float3>> { port(named: "inputScales") }
    public var outputTransforms: NodePort<GPUStream<simd_float4x4>> { port(named: "outputTransforms") }

    private let operationKernel = StreamOperationKernel()
    private var kernelChanged = true
    private var executionStatus: NodeStatus?

    private struct ComposeTransformsUniforms
    {
        var count: UInt32
        var reserved0: UInt32 = 0
        var reserved1: UInt32 = 0
        var reserved2: UInt32 = 0
    }

    override public func enableExecution(renderer: GraphRenderer) throws
    {
        operationKernel.compile(source: Self.kernelSource, device: context.device)
        kernelChanged = true
        invalidatePresentation()
        try super.enableExecution(renderer: renderer)
    }

    override public func disableExecution(renderer: GraphRenderer) throws
    {
        operationKernel.release()
        try super.disableExecution(renderer: renderer)
    }

    override public func deriveStatuses() -> [NodeStatus]
    {
        [operationKernel.failure.map { NodeStatus.error($0) }, executionStatus].compactMap { $0 }
    }

    private func setExecutionStatus(_ status: NodeStatus?)
    {
        guard status != executionStatus else { return }
        executionStatus = status
        invalidatePresentation()
    }

    override public func execute(renderer: GraphRenderer,
                                 executionInfo: GraphExecutionInfo,
                                 renderPassDescriptor: MTLRenderPassDescriptor,
                                 commandBuffer: MTLCommandBuffer) throws
    {
        let kernelJustChanged = kernelChanged
        kernelChanged = false
        let inputsChanged = ports.contains { $0.kind == .Inlet && $0.valueDidChange }
        guard kernelJustChanged || inputsChanged else { return }

        let names = ["Positions", "Rotations", "Scales"]
        guard let combined = GPUStreamCount.combined([inputPositions.value?.count, inputRotations.value?.count, inputScales.value?.count]) else
        {
            setExecutionStatus(nil)
            outputTransforms.send(nil)
            return
        }
        setExecutionStatus(combined.difference.map {
            .warning($0.warning(shorterName: names[$0.shorter], longerName: names[$0.longer]))
        })

        var uniforms = ComposeTransformsUniforms(count: UInt32(combined.capacity))
        try operationKernel.encode(uniforms: &uniforms, inputs: [inputPositions, inputRotations, inputScales], count: combined,
                                   outputType: .Transform, output: outputTransforms, label: "Stream Transform Compose",
                                   commandBuffer: commandBuffer, allocator: context.gpuAllocator)
    }

    static let kernelSource = StreamOperationKernel.source(
        inputs: [StreamKernelField(name: "positions", elementType: .Vector3),
                 StreamKernelField(name: "rotations", elementType: .Vector4),
                 StreamKernelField(name: "scales", elementType: .Vector3)],
        uniforms: """
        struct StreamOperationUniforms {
            uint count;
            uint reserved0;
            uint reserved1;
            uint reserved2;
        };
        """,
        helpers: "",
        outputType: .Transform,
        body: """
            const float3 position = fabricOperand(inputs.positions, id, float3(0.0));
            float4 q = fabricOperand(inputs.rotations, id, float4(0.0, 0.0, 0.0, 1.0));
            q = length(q) > 1e-8 ? normalize(q) : float4(0.0, 0.0, 0.0, 1.0);
            const float3 scale = fabricOperand(inputs.scales, id, float3(1.0));
            // The rotated axes, as simd_float4x4(simd_quatf) makes them.
            const float x = q.x, y = q.y, z = q.z, w = q.w;
            const float3 axisX = float3(1.0 - 2.0 * (y * y + z * z), 2.0 * (x * y + z * w), 2.0 * (x * z - y * w));
            const float3 axisY = float3(2.0 * (x * y - z * w), 1.0 - 2.0 * (x * x + z * z), 2.0 * (y * z + x * w));
            const float3 axisZ = float3(2.0 * (x * z + y * w), 2.0 * (y * z - x * w), 1.0 - 2.0 * (x * x + y * y));
            value = float4x4(float4(axisX * scale.x, 0.0), float4(axisY * scale.y, 0.0), float4(axisZ * scale.z, 0.0), float4(position, 1.0));
        """)
}
