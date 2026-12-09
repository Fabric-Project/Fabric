//
//  StreamVortexNode.swift
//  Fabric
//

import Foundation
import Metal
import Satin
import simd

/// A force around an axis for each position on the GPU, so particles swirl about it: add it to their
/// velocities. A negative Strength turns the other way.
public final class StreamVortexNode: Node
{
    override public class var name: String { "Stream Vortex" }
    override public class var nodeType: Node.NodeType { .Streams }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String { "A force around the line through Center along Axis for each position on the GPU, Strength long, turning counterclockwise looking down Axis; negative turns the other way. Pull draws positions toward the axis. With a Radius it fades to nothing at that distance; 0 reaches everywhere. Add it to particles' velocities." }

    override public class func registerPorts(context: Context) -> [(name: String, port: Port)]
    {
        super.registerPorts(context: context) + [
            ("inputPositions", NodePort<GPUStream<simd_float3>>(name: "Positions", kind: .Inlet, description: "Where to compute the force")),
            ("inputCenter", ParameterPort(parameter: Float3Parameter("Center", .zero, .inputfield, "A point on the axis"))),
            ("inputAxis", ParameterPort(parameter: Float3Parameter("Axis", simd_float3(0, 1, 0), .inputfield, "The direction the vortex turns around"))),
            ("inputStrength", ParameterPort(parameter: FloatParameter("Strength", 1, .inputfield, "How strong the swirl is; negative turns the other way"))),
            ("inputPull", ParameterPort(parameter: FloatParameter("Pull", 0, .inputfield, "How strongly positions are drawn toward the axis; negative pushes out"))),
            ("inputRadius", ParameterPort(parameter: FloatParameter("Radius", 0, .inputfield, "The distance from the axis at which the force fades to nothing; 0 reaches everywhere"))),
            ("outputForce", NodePort<GPUStream<simd_float3>>(name: "Force", kind: .Outlet, description: "One force per position")),
        ]
    }

    public var inputPositions: NodePort<GPUStream<simd_float3>> { port(named: "inputPositions") }
    public var inputCenter: ParameterPort<simd_float3> { port(named: "inputCenter") }
    public var inputAxis: ParameterPort<simd_float3> { port(named: "inputAxis") }
    public var inputStrength: ParameterPort<Float> { port(named: "inputStrength") }
    public var inputPull: ParameterPort<Float> { port(named: "inputPull") }
    public var inputRadius: ParameterPort<Float> { port(named: "inputRadius") }
    public var outputForce: NodePort<GPUStream<simd_float3>> { port(named: "outputForce") }

    private let operationKernel = StreamOperationKernel()

    override public func enableExecution(renderer: GraphRenderer) throws
    {
        operationKernel.compile(source: Self.kernelSource, device: context.device)
        invalidatePresentation()
        try super.enableExecution(renderer: renderer)
    }

    override public func disableExecution(renderer: GraphRenderer) throws
    {
        operationKernel.release()
        try super.disableExecution(renderer: renderer)
    }

    override public func deriveStatuses() -> [NodeStatus] { operationKernel.failure.map { [NodeStatus.error($0)] } ?? [] }

    private struct Uniforms
    {
        var count: UInt32
        var strength: Float
        var pull: Float
        var radius: Float
        var center: simd_float4
        var axis: simd_float4
    }

    private static let kernelSource = StreamOperationKernel.source(
        inputs: [StreamKernelField(name: "positions", elementType: .Vector3)],
        uniforms: """
        struct StreamOperationUniforms {
            uint count;
            float strength;
            float pull;
            float radius;
            float4 center;
            float4 axis;
        };
        """,
        helpers: "",
        outputType: .Vector3,
        body: """
            const float axisLength = length(uniforms.axis.xyz);
            const float3 axis = axisLength > 1e-6 ? uniforms.axis.xyz / axisLength : float3(0.0, 1.0, 0.0);
            const float3 offset = inputs.positions.read(id) - uniforms.center.xyz;
            const float3 radial = offset - axis * dot(offset, axis);
            const float distance = length(radial);
            const float falloff = uniforms.radius > 0.0 ? saturate(1.0 - distance / uniforms.radius) : 1.0;
            const float3 outward = distance > 1e-6 ? radial / distance : float3(0.0);
            value = (cross(axis, outward) * uniforms.strength - outward * uniforms.pull) * falloff;
        """)

    override public func execute(renderer: GraphRenderer,
                                 executionInfo: GraphExecutionInfo,
                                 renderPassDescriptor: MTLRenderPassDescriptor,
                                 commandBuffer: MTLCommandBuffer) throws
    {
        guard let count = inputPositions.value?.count else
        {
            outputForce.send(nil)
            return
        }

        let inputsChanged = ports.contains { $0.kind == .Inlet && $0.valueDidChange }
        guard inputsChanged || outputForce.value == nil else { return }

        var uniforms = Uniforms(count: UInt32(count.capacity),
                                strength: inputStrength.value ?? 1,
                                pull: inputPull.value ?? 0,
                                radius: max(inputRadius.value ?? 0, 0),
                                center: simd_float4(inputCenter.value ?? .zero, 0),
                                axis: simd_float4(inputAxis.value ?? simd_float3(0, 1, 0), 0))
        try operationKernel.encode(uniforms: &uniforms, inputs: [inputPositions], count: .init(count), outputType: .Vector3, output: outputForce,
                                   label: "Stream Vortex", commandBuffer: commandBuffer, allocator: context.gpuAllocator)
    }
}
