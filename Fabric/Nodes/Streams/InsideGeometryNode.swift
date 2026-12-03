//
//  InsideGeometryNode.swift
//  Fabric
//

import Foundation
import Metal
import Satin
import simd

/// Whether each position lies inside a mesh, on the GPU: a 0 to 1 mask, and the signed distance to
/// the surface (negative inside).
///
/// Inside is decided by the generalized winding number (Jacobson et al. 2013): the solid angle the
/// surface subtends at the point, over 4π. It is 1 inside a closed mesh and 0 outside, and degrades
/// gracefully on meshes with holes or overlaps, where a ray-crossing count would flip. Either
/// winding order works. Each point visits every triangle, so this suits meshes of thousands of
/// triangles rather than millions.
public final class InsideGeometryNode: Node
{
    override public class var name: String { "Stream Inside Geometry" }
    override public class var nodeType: Node.NodeType { .Streams }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String
    {
        "Masks positions by whether they lie inside a mesh, on the GPU: 1 inside, 0 outside, fading over Softness across the surface, and the signed distance to it (negative inside). Works on meshes with holes; each point tests every triangle."
    }

    override public class func registerPorts(context: Context) -> [(name: String, port: Port)]
    {
        super.registerPorts(context: context) + [
            ("inputPositions", NodePort<GPUStream<simd_float3>>(name: "Positions", kind: .Inlet, description: "The positions to test")),
            ("inputGeometry", NodePort<Geometry>(name: "Geometry", kind: .Inlet, description: "The mesh: triangles, ideally closed")),
            ("inputTransform", PortType.Transform.makeFreshPort(name: "Transform", kind: .Inlet, description: "Places the mesh among the positions, as a Mesh's transform does; none leaves it in its own space")),
            ("inputSoftness", ParameterPort(parameter: FloatParameter("Softness", 0, .inputfield, "How far either side of the surface the mask fades, in scene units; 0 is a hard edge"))),
            ("outputMask", NodePort<GPUStream<Float>>(name: "Mask", kind: .Outlet, description: "1 inside, 0 outside, one per position")),
            ("outputDistance", NodePort<GPUStream<Float>>(name: "Distance", kind: .Outlet, description: "The signed distance to the surface, negative inside, one per position")),
        ]
    }

    public var inputPositions: NodePort<GPUStream<simd_float3>> { port(named: "inputPositions") }
    public var inputGeometry: NodePort<Geometry> { port(named: "inputGeometry") }
    public var inputTransform: NodePort<simd_float4x4> { port(named: "inputTransform") }
    public var inputSoftness: ParameterPort<Float> { port(named: "inputSoftness") }
    public var outputMask: NodePort<GPUStream<Float>> { port(named: "outputMask") }
    public var outputDistance: NodePort<GPUStream<Float>> { port(named: "outputDistance") }

    private let kernel = ComputeKernel()
    private var placeholder: MTLBuffer?
    private var layoutScratch = ContiguousArray<StreamKernel.Layout>()
    private var failure: String? { didSet { if failure != oldValue { invalidatePresentation() } } }

    /// The pose last read: Transform Pieces poses the same geometry object again when only its
    /// transforms change, so a new pose is noticed by its palette's version, not a new input.
    private var lastPose: (palette: ObjectIdentifier, version: Int)?

    /// A posed geometry can change pose with no new input: run every frame while one is connected.
    override public var isDirty: Bool { super.isDirty || inputGeometry.value?.jointPalette != nil }

    /// Brings the geometry's pose up to date and says whether it moved since the last read.
    private func poseChanged() -> Bool
    {
        guard let geometry = inputGeometry.value else
        {
            defer { lastPose = nil }
            return lastPose != nil
        }
        // A posed view applies new transforms to its palette when updated.
        geometry.update()
        let pose = geometry.jointPalette.map { (palette: ObjectIdentifier($0), version: $0.poseVersion) }
        defer { lastPose = pose }
        return pose?.palette != lastPose?.palette || pose?.version != lastPose?.version
    }

    override public func enableExecution(renderer: GraphRenderer) throws
    {
        kernel.compile(source: Self.kernelSource, functionNames: [Self.gatherFunction, Self.testFunction], device: context.device)
        if placeholder == nil { placeholder = context.device.makeBuffer(length: 64, options: .storageModeShared) }
        try super.enableExecution(renderer: renderer)
    }

    override public func disableExecution(renderer: GraphRenderer) throws
    {
        kernel.release()
        try super.disableExecution(renderer: renderer)
    }

    override public func deriveStatuses() -> [NodeStatus]
    {
        (kernel.failure ?? failure).map { [NodeStatus.error($0)] } ?? []
    }

    override public func execute(renderer: GraphRenderer,
                                 executionInfo: GraphExecutionInfo,
                                 renderPassDescriptor: MTLRenderPassDescriptor,
                                 commandBuffer: MTLCommandBuffer) throws
    {
        // Read every execution, so the last pose stays current whatever else changed.
        let posed = poseChanged()
        guard ports.contains(where: { $0.kind == .Inlet && $0.valueDidChange }) || outputMask.value == nil || posed else { return }

        guard let positions = inputPositions.value, let geometry = inputGeometry.value,
              let pipelines = kernel.pipelines, pipelines.count == 2, let placeholder
        else
        {
            outputMask.send(nil)
            outputDistance.send(nil)
            return
        }

        let triangles: GeometryTriangles
        do
        {
            triangles = try GeometryTriangles(geometry: geometry, allocator: context.gpuAllocator)
            failure = nil
        }
        catch
        {
            failure = "\(error)"
            outputMask.send(nil)
            outputDistance.send(nil)
            return
        }

        let count = positions.count
        let capacity = count.capacity
        let floatLayout = AttributeLayout(scalar: .float32, components: 1, byteOffset: 0, byteStride: 4)

        let maskBuffer = try context.gpuAllocator.makeBuffer(length: max(capacity, 1) * 4, memoryClass: .gpuOnly, label: "Stream Inside Geometry Mask")
        let distanceBuffer = try context.gpuAllocator.makeBuffer(length: max(capacity, 1) * 4, memoryClass: .gpuOnly, label: "Stream Inside Geometry Distance")
        // The live triangles in the positions' space, three float4s each (w = 1 for a valid one).
        let gathered = try context.gpuAllocator.makeBuffer(length: max(triangles.triangleCapacity, 1) * 48, memoryClass: .gpuOnly,
                                                           label: "Stream Inside Geometry Triangles")

        var uniforms = Uniforms(transform: inputTransform.value ?? matrix_identity_float4x4,
                                count: UInt32(capacity),
                                triangleCapacity: UInt32(triangles.triangleCapacity),
                                softness: max(inputSoftness.value ?? 0, 0))

        guard let encoder = commandBuffer.makeComputeCommandEncoder() else
        {
            throw FabricError(.execution(.gpu), severity: .recoverable, message: "Unable to encode Stream Inside Geometry")
        }
        encoder.label = "Stream Inside Geometry"

        if triangles.triangleCapacity > 0
        {
            encoder.setComputePipelineState(pipelines[0])
            encoder.setBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
            encoder.setBuffer(gathered, offset: 0, index: 1)
            triangles.bind(encoder: encoder, firstBuffer: 2, placeholder: placeholder)
            BaseGPUPointsNode.dispatchPerPoint(encoder, pipeline: pipelines[0], count: triangles.triangleCapacity)
        }

        if capacity > 0
        {
            encoder.setComputePipelineState(pipelines[1])
            encoder.setBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
            encoder.setBuffer(maskBuffer, offset: 0, index: 1)
            encoder.setBuffer(distanceBuffer, offset: 0, index: 2)
            encoder.setBuffer(gathered, offset: 0, index: 3)
            StreamKernel.bind([inputPositions], encoder: encoder, firstBuffer: 4, placeholder: placeholder, layouts: &layoutScratch)
            triangles.bind(encoder: encoder, firstBuffer: 7, placeholder: placeholder)
            BaseGPUPointsNode.dispatchPerPoint(encoder, pipeline: pipelines[1], count: capacity)
        }
        encoder.endEncoding()

        // The outputs count what the positions count, a GPU-written count included.
        try outputMask.sendStream(attribute: PublishedAttribute(adopting: maskBuffer, layout: floatLayout, count: capacity), count: count)
        try outputDistance.sendStream(attribute: PublishedAttribute(adopting: distanceBuffer, layout: floatLayout, count: capacity), count: count)
    }

    // MARK: Kernels

    private struct Uniforms
    {
        var transform: simd_float4x4
        var count: UInt32
        var triangleCapacity: UInt32
        var softness: Float
        var reserved: Float = 0
    }

    private static let gatherFunction = "insideGeometryGather"
    private static let testFunction = "insideGeometryTest"

    private static let kernelSource = """
    #include <metal_stdlib>
    using namespace metal;

    \(StreamKernel.preamble)

    \(GeometryTriangles.source)

    struct InsideGeometryUniforms {
        float4x4 transform;
        uint count;
        uint triangleCapacity;
        float softness;
        float reserved;
    };

    /// Each live triangle, transformed into the positions' space once, so the per-point loop reads
    /// three float4s per triangle and nothing else. w = 0 marks a slot with no triangle.
    kernel void insideGeometryGather(constant InsideGeometryUniforms &uniforms [[buffer(0)]],
                                     device float4 *triangles [[buffer(1)]],
    \(GeometryTriangles.parameters(firstBuffer: 2))
                                     uint t [[thread_position_in_grid]]) {
        if (t >= uniforms.triangleCapacity) { return; }
    \(GeometryTriangles.initializer(name: "geometry"))
        uint3 v;
        const bool valid = t < geometry.triangleCount() && geometry.triangle(t, v);
        for (uint corner = 0; corner < 3; ++corner) {
            const float3 p = valid ? (uniforms.transform * float4(geometry.position(v[corner]), 1.0)).xyz : float3(0.0);
            triangles[3 * t + corner] = float4(p, valid ? 1.0 : 0.0);
        }
    }

    /// The squared distance from p to triangle abc (Ericson, Real-Time Collision Detection 5.1.5).
    inline float pointTriangleDistanceSquared(float3 p, float3 a, float3 b, float3 c) {
        const float3 ab = b - a, ac = c - a, ap = p - a;
        const float d1 = dot(ab, ap), d2 = dot(ac, ap);
        if (d1 <= 0.0 && d2 <= 0.0) { return length_squared(ap); }
        const float3 bp = p - b;
        const float d3 = dot(ab, bp), d4 = dot(ac, bp);
        if (d3 >= 0.0 && d4 <= d3) { return length_squared(bp); }
        const float vc = d1 * d4 - d3 * d2;
        if (vc <= 0.0 && d1 >= 0.0 && d3 <= 0.0) { return length_squared(ap - ab * (d1 / (d1 - d3))); }
        const float3 cp = p - c;
        const float d5 = dot(ab, cp), d6 = dot(ac, cp);
        if (d6 >= 0.0 && d5 <= d6) { return length_squared(cp); }
        const float vb = d5 * d2 - d1 * d6;
        if (vb <= 0.0 && d2 >= 0.0 && d6 <= 0.0) { return length_squared(ap - ac * (d2 / (d2 - d6))); }
        const float va = d3 * d6 - d5 * d4;
        if (va <= 0.0 && (d4 - d3) >= 0.0 && (d5 - d6) >= 0.0) {
            return length_squared(bp - (c - b) * ((d4 - d3) / ((d4 - d3) + (d5 - d6))));
        }
        const float denominator = 1.0 / (va + vb + vc);
        return length_squared(ap - ab * (vb * denominator) - ac * (vc * denominator));
    }

    kernel void insideGeometryTest(constant InsideGeometryUniforms &uniforms [[buffer(0)]],
                                   device float *mask [[buffer(1)]],
                                   device float *distance [[buffer(2)]],
                                   device const float4 *triangles [[buffer(3)]],
                                   device const uchar *positionsStreamData [[buffer(4)]],
                                   device const uint *positionsStreamCount [[buffer(5)]],
                                   constant FabricStreamLayout *streamLayouts [[buffer(6)]],
    \(GeometryTriangles.parameters(firstBuffer: 7))
                                   uint id [[thread_position_in_grid]]) {
        if (id >= uniforms.count) { return; }
        FabricFloat3Stream positions;
        positions.stream.data = positionsStreamData;
        positions.stream.gpuCount = positionsStreamCount;
        positions.stream.layout = streamLayouts[0];
        if (id >= positions.count()) { mask[id] = 0.0; distance[id] = 0.0; return; }
    \(GeometryTriangles.initializer(name: "geometry"))

        const float3 p = positions.read(id);
        const uint triangleCount = min(geometry.triangleCount(), uniforms.triangleCapacity);
        float windingSum = 0.0;
        float nearest = INFINITY;
        for (uint t = 0; t < triangleCount; ++t) {
            const float4 A = triangles[3 * t], B = triangles[3 * t + 1], C = triangles[3 * t + 2];
            if (A.w == 0.0) { continue; }
            // Van Oosterom and Strackee: atan2 of the solid angle's half-tangent, so the sum over
            // triangles is Ω / 2.
            const float3 a = A.xyz - p, b = B.xyz - p, c = C.xyz - p;
            const float la = length(a), lb = length(b), lc = length(c);
            const float numerator = dot(a, cross(b, c));
            const float denominator = la * lb * lc + dot(a, b) * lc + dot(b, c) * la + dot(c, a) * lb;
            windingSum += atan2(numerator, denominator);
            nearest = min(nearest, pointTriangleDistanceSquared(p, A.xyz, B.xyz, C.xyz));
        }

        // No valid triangle, none at all or a GPU-written count of zero: no surface to be inside or
        // near, so outside at any Softness and infinitely far.
        if (isinf(nearest)) { mask[id] = 0.0; distance[id] = INFINITY; return; }

        // w = Ω / 4π. Its sign follows the winding order, so either order counts as inside.
        const float winding = windingSum / (2.0 * M_PI_F);
        const bool inside = abs(winding) > 0.5;
        const float unsignedDistance = sqrt(nearest);
        const float signedDistance = inside ? -unsignedDistance : unsignedDistance;
        distance[id] = signedDistance;
        mask[id] = uniforms.softness > 0.0 ? 1.0 - smoothstep(-uniforms.softness, uniforms.softness, signedDistance)
                                            : (inside ? 1.0 : 0.0);
    }
    """
}
