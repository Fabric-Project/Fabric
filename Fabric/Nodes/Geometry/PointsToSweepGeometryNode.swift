//
//  PointsToSweepGeometryNode.swift
//  Fabric
//

import Foundation
import Satin
import Metal
import simd

/// Sweeps a profile along points into tube geometry on the GPU, with no readback, for a Mesh with
/// any material.
public final class PointsToSweepGeometryNode: BaseGeometryNode
{
    override public class var name: String { "Points to Sweep Geometry" }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String { "Sweeps a profile along points into tubes on the GPU, one tube per stroke: each point places a ring of the profile, turned along the path without twisting, and neighbouring rings join. Bends keep their width instead of pinching, open strokes are capped flat at their ends, and a stroke whose last point repeats its first point's position closes with no seam. The profile is a stream of 2D points, a closed outline either way round, such as a circle; a last point that repeats the first, as a closed Points Ring's does, is left out. Sizes multiply the radius, Colors color each ring, and Normals, or else Rotations, turn the profile's up to face them. A new stroke starts at each point whose strokeStart attribute is set: branches are separate strokes, so start each inside its parent and it overlaps it; nothing is welded. Connect the geometry to a Mesh, with any material." }

    override public class func registerPorts(context: Context) -> [(name: String, port: Port)]
    {
        [
            ("inputPoints", NodePort<Satin.Points>(name: "Points", kind: .Inlet, description: "The points to sweep along, in order, breaking where a point's strokeStart is set. Each point's size multiplies the radius, its color colors its ring, and its normal, or else its rotation turning +y, is the way the profile's up faces")),
            ("inputProfile", NodePort<GPUStream<simd_float2>>(name: "Profile", kind: .Inlet, description: "The outline swept along the points: 2D points in order around a closed shape, either way round, at least three")),
            ("inputRadius", ParameterPort(parameter: FloatParameter("Radius", 0.05, .inputfield, "Scales the profile, in world units"))),
            ("inputCaps", ParameterPort(parameter: BoolParameter("Caps", true, .button, "When enabled, open strokes are capped flat at their ends"))),
            ("inputClosed", ParameterPort(parameter: BoolParameter("Close All", false, .button, "When enabled, every stroke returns to its first point"))),
        ] + super.registerPorts(context: context)
    }

    public var inputPoints: NodePort<Satin.Points> { port(named: "inputPoints") }
    public var inputProfile: NodePort<GPUStream<simd_float2>> { port(named: "inputProfile") }
    public var inputRadius: ParameterPort<Float> { port(named: "inputRadius") }
    public var inputCaps: ParameterPort<Bool> { port(named: "inputCaps") }
    public var inputClosed: ParameterPort<Bool> { port(named: "inputClosed") }

    override public var geometry: Geometry { sweptGeometry }

    private lazy var sweptGeometry = Geometry(context: self.context, primitiveType: self.primitiveType())

    private let kernel = ComputeKernel()

    /// Compiles the sweep here, never in `execute`.
    override public func enableExecution(renderer: GraphRenderer) throws
    {
        kernel.compile(source: GPUPathSweep.source, functionNames: GPUPathSweep.functionNames, device: context.device)
        invalidatePresentation()
        try super.enableExecution(renderer: renderer)
    }

    override public func disableExecution(renderer: GraphRenderer) throws
    {
        kernel.release()
        try super.disableExecution(renderer: renderer)
    }

    /// Why the last execution drew nothing, other than a kernel that didn't compile.
    private var executionStatus: NodeStatus?

    /// Whether the geometry holds a sweep of the current inputs.
    private var hasSweep = false

    override public func deriveStatuses() -> [NodeStatus]
    {
        [kernel.failure.map { NodeStatus.error($0) }, executionStatus].compactMap { $0 }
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
        var shouldOutput = evaluate(geometry: geometry, atTime: executionInfo.timing.time)

        if ports.contains(where: { $0.kind == .Inlet && $0.valueDidChange })
        {
            do
            {
                hasSweep = try sweep(commandBuffer: commandBuffer)
            }
            catch
            {
                hasSweep = false
                setExecutionStatus(.error((error as? FabricError)?.message ?? error.localizedDescription))
                outputGeometry.send(nil)
                throw error
            }
            guard hasSweep else
            {
                outputGeometry.send(nil)
                return
            }
            shouldOutput = true
        }

        // The geometry still holds the last sweep that worked; after a failure it is not sent again.
        if shouldOutput && hasSweep
        {
            outputGeometry.send(geometry)
        }
    }

    /// Sweeps the profile along the points into the geometry; false when there is nothing to draw.
    private func sweep(commandBuffer: MTLCommandBuffer) throws -> Bool
    {
        guard let points = inputPoints.value else
        {
            setExecutionStatus(nil)
            return false
        }
        guard let profile = inputProfile.value else
        {
            setExecutionStatus(.warning("Connect a Profile, a stream of 2D points such as a circle, to sweep along the points."))
            return false
        }
        if case let .known(count) = profile.count, count < 3
        {
            setExecutionStatus(.warning("The Profile needs at least three points."))
            return false
        }
        setExecutionStatus(nil)
        guard let compiled = kernel.pipelines, let pipelines = GPUPathSweep.Pipelines(compiled) else { return false }

        let profileCount: PointsDrawArguments?
        if case let .gpu(arguments, _) = profile.count { profileCount = arguments } else { profileCount = nil }
        let options = GPUPathSweep.Options(radius: inputRadius.value ?? 0.05, caps: inputCaps.value ?? true, closesAll: inputClosed.value ?? false)
        do
        {
            guard let tubes = try GPUPathSweep.encode(points: points,
                                                      profile: GPUPathSweep.Profile(attribute: profile.attribute, capacity: profile.count.capacity,
                                                                                    count: profileCount),
                                                      options: options, pipelines: pipelines, commandBuffer: commandBuffer,
                                                      allocator: context.gpuAllocator)
            else { return false }
            sweptGeometry.setPoints(tubes)
            return true
        }
        catch GPUPathSweep.SweepError.unsupportedLayout(let attribute)
        {
            throw FabricError(.execution(.failed), severity: .recoverable,
                              message: "Points to Sweep Geometry can't read these points' \(attribute) attribute: it needs floats, or uint8 for strokeStart.")
        }
        catch GPUPathSweep.SweepError.unsupportedProfileLayout
        {
            throw FabricError(.execution(.failed), severity: .recoverable,
                              message: "Points to Sweep Geometry can't read this Profile: it needs 32-bit float 2D points.")
        }
        catch GPUPathSweep.SweepError.tooManyVertices(let vertexCount)
        {
            throw FabricError(.execution(.failed), severity: .recoverable,
                              message: "This sweep could need \(vertexCount) vertices, more than the GPU's \(GPUStrokeTessellation.maximumVertexCount(device: context.device)) on this device. Use fewer profile points, or sweep fewer points.")
        }
    }
}
