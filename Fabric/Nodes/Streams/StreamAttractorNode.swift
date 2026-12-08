//
//  StreamAttractorNode.swift
//  Fabric
//

import Foundation
import Metal
import Satin
import simd

/// A force toward a point for each position on the GPU, or away from it with a negative Strength:
/// add it to particles' velocities.
public final class StreamAttractorNode: Node
{
    override public class var name: String { "Stream Attractor" }
    override public class var nodeType: Node.NodeType { .Streams }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String { "A force toward Center for each position on the GPU, Strength long; a negative Strength repels. With a Radius it fades to nothing at that distance; 0 reaches everywhere. Add it to particles' velocities." }

    override public class func registerPorts(context: Context) -> [(name: String, port: Port)]
    {
        super.registerPorts(context: context) + [
            ("inputPositions", NodePort<GPUStream<simd_float3>>(name: "Positions", kind: .Inlet, description: "Where to compute the force")),
            ("inputCenter", ParameterPort(parameter: Float3Parameter("Center", .zero, .inputfield, "The point that attracts"))),
            ("inputStrength", ParameterPort(parameter: FloatParameter("Strength", 1, .inputfield, "How strong the pull is; negative pushes away"))),
            ("inputRadius", ParameterPort(parameter: FloatParameter("Radius", 0, .inputfield, "The distance at which the force fades to nothing; 0 reaches everywhere"))),
            ("outputForce", NodePort<GPUStream<simd_float3>>(name: "Force", kind: .Outlet, description: "One force per position")),
        ]
    }

    public var inputPositions: NodePort<GPUStream<simd_float3>> { port(named: "inputPositions") }
    public var inputCenter: ParameterPort<simd_float3> { port(named: "inputCenter") }
    public var inputStrength: ParameterPort<Float> { port(named: "inputStrength") }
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
        var radius: Float
        var reserved: Float = 0
        var center: simd_float4
    }

    private static let kernelSource = StreamOperationKernel.source(
        inputs: [StreamKernelField(name: "positions", elementType: .Vector3)],
        uniforms: """
        struct StreamOperationUniforms {
            uint count;
            float strength;
            float radius;
            float reserved;
            float4 center;
        };
        """,
        helpers: "",
        outputType: .Vector3,
        body: """
            const float3 offset = uniforms.center.xyz - inputs.positions.read(id);
            const float distance = length(offset);
            const float falloff = uniforms.radius > 0.0 ? saturate(1.0 - distance / uniforms.radius) : 1.0;
            value = distance > 1e-6 ? offset / distance * (uniforms.strength * falloff) : float3(0.0);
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
                                radius: max(inputRadius.value ?? 0, 0),
                                center: simd_float4(inputCenter.value ?? .zero, 0))
        try operationKernel.encode(uniforms: &uniforms, inputs: [inputPositions], count: .init(count), outputType: .Vector3, output: outputForce,
                                   label: "Stream Attractor", commandBuffer: commandBuffer, allocator: context.gpuAllocator)
    }
}
