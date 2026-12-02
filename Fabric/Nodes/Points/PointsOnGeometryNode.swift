//
//  PointsOnGeometryNode.swift
//  Fabric
//

import Foundation
import Metal
import Satin
import simd

/// Count random points spread evenly over a mesh's surface, on the GPU: each triangle gets points
/// in proportion to its area. Each point carries the surface's normal and texture coordinates
/// there, and which triangle it lies on. The same Seed gives the same points.
public final class PointsOnGeometryNode: Node
{
    override public class var name: String { "Points On Geometry" }
    override public class var nodeType: Node.NodeType { .Points }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String
    {
        "Scatters Count random points evenly over a mesh's surface on the GPU, by area, with the surface's normal and texture coordinates at each and the triangle it lies on. The same Seed gives the same points."
    }

    override public class func registerPorts(context: Context) -> [(name: String, port: Port)]
    {
        super.registerPorts(context: context) + [
            ("inputGeometry", NodePort<Geometry>(name: "Geometry", kind: .Inlet, description: "The mesh to scatter over: triangles")),
            ("inputCount", ParameterPort(parameter: IntParameter("Count", 10_000, .inputfield, "How many points"))),
            ("inputSeed", ParameterPort(parameter: IntParameter("Seed", 0, .inputfield, "Picks which random points; the same seed gives the same points"))),
            ("inputTransform", PortType.Transform.makeFreshPort(name: "Transform", kind: .Inlet, description: "Places the mesh, as a Mesh's transform does; none leaves it in its own space")),
            ("outputPoints", NodePort<Satin.Points>(name: "Points", kind: .Outlet, description: "The points, with normals and texture coordinates")),
            ("outputPositions", NodePort<GPUStream<simd_float3>>(name: "Positions", kind: .Outlet, description: "One position per point")),
            ("outputNormals", NodePort<GPUStream<simd_float3>>(name: "Normals", kind: .Outlet, description: "The surface's normal at each point: interpolated when the mesh has normals, else its triangle's")),
            ("outputTexcoords", NodePort<GPUStream<simd_float2>>(name: "Texcoords", kind: .Outlet, description: "The surface's texture coordinates at each point; zero when the mesh has none")),
            ("outputTriangleIndices", NodePort<GPUStream<Int>>(name: "Triangle Indices", kind: .Outlet, description: "The triangle each point lies on")),
        ]
    }

    public var inputGeometry: NodePort<Geometry> { port(named: "inputGeometry") }
    public var inputCount: ParameterPort<Int> { port(named: "inputCount") }
    public var inputSeed: ParameterPort<Int> { port(named: "inputSeed") }
    public var inputTransform: NodePort<simd_float4x4> { port(named: "inputTransform") }
    public var outputPoints: NodePort<Satin.Points> { port(named: "outputPoints") }
    public var outputPositions: NodePort<GPUStream<simd_float3>> { port(named: "outputPositions") }
    public var outputNormals: NodePort<GPUStream<simd_float3>> { port(named: "outputNormals") }
    public var outputTexcoords: NodePort<GPUStream<simd_float2>> { port(named: "outputTexcoords") }
    public var outputTriangleIndices: NodePort<GPUStream<Int>> { port(named: "outputTriangleIndices") }

    private let kernel = ComputeKernel()
    private var placeholder: MTLBuffer?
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
        kernel.compile(source: Self.kernelSource, functionNames: Self.functionNames, device: context.device)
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

    private func clearOutputs()
    {
        outputPoints.send(nil, force: true)
        outputPositions.send(nil)
        outputNormals.send(nil)
        outputTexcoords.send(nil)
        outputTriangleIndices.send(nil)
    }

    override public func execute(renderer: GraphRenderer,
                                 executionInfo: GraphExecutionInfo,
                                 renderPassDescriptor: MTLRenderPassDescriptor,
                                 commandBuffer: MTLCommandBuffer) throws
    {
        // Read every execution, so the last pose stays current whatever else changed.
        let posed = poseChanged()
        guard ports.contains(where: { $0.kind == .Inlet && $0.valueDidChange }) || outputPoints.value == nil || posed else { return }

        let count = max(inputCount.value ?? 0, 0)
        guard count > 0, let geometry = inputGeometry.value,
              let pipelines = kernel.pipelines, pipelines.count == Self.functionNames.count, let placeholder
        else
        {
            clearOutputs()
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
            clearOutputs()
            return
        }

        let allocator = context.gpuAllocator
        let triangleSlots = max(triangles.triangleCapacity, 1)
        let cumulativeAreas = try allocator.makeBuffer(length: triangleSlots * 4, memoryClass: .gpuOnly, label: "Points On Geometry Areas")
        let positions = try allocator.makeBuffer(length: count * 16, memoryClass: .gpuOnly, label: "Points On Geometry Positions")
        let normals = try allocator.makeBuffer(length: count * 16, memoryClass: .gpuOnly, label: "Points On Geometry Normals")
        let texcoords = try allocator.makeBuffer(length: count * 8, memoryClass: .gpuOnly, label: "Points On Geometry Texcoords")
        let triangleIndices = try allocator.makeBuffer(length: count * 4, memoryClass: .gpuOnly, label: "Points On Geometry Triangles")

        let transform = inputTransform.value ?? matrix_identity_float4x4
        let linear = simd_float3x3(simd_make_float3(transform.columns.0), simd_make_float3(transform.columns.1), simd_make_float3(transform.columns.2))
        let normalMatrix = abs(linear.determinant) > 1e-12 ? linear.inverse.transpose : linear
        var uniforms = Uniforms(transform: transform, normalMatrix: normalMatrix,
                                count: UInt32(count), triangleCapacity: UInt32(triangles.triangleCapacity),
                                seed: UInt32(truncatingIfNeeded: inputSeed.value ?? 0))

        let scanScratch = try Self.makeScanScratch(count: triangles.triangleCapacity, allocator: allocator)

        guard let encoder = commandBuffer.makeComputeCommandEncoder() else
        {
            throw FabricError(.execution(.gpu), severity: .recoverable, message: "Unable to encode Points On Geometry")
        }
        encoder.label = "Points On Geometry"

        // Each triangle's area, then the running total, so a point picks a triangle by area with one search.
        if triangles.triangleCapacity > 0
        {
            encoder.setComputePipelineState(pipelines[0])
            encoder.setBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
            encoder.setBuffer(cumulativeAreas, offset: 0, index: 1)
            triangles.bind(encoder: encoder, firstBuffer: 2, placeholder: placeholder)
            BaseGPUPointsNode.dispatchPerPoint(encoder, pipeline: pipelines[0], count: triangles.triangleCapacity)
            Self.encodeInclusiveScan(cumulativeAreas, count: triangles.triangleCapacity, scratch: scanScratch[...], encoder: encoder,
                                     scan: pipelines[2], addOffsets: pipelines[3])
        }

        encoder.setComputePipelineState(pipelines[1])
        encoder.setBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
        encoder.setBuffer(cumulativeAreas, offset: 0, index: 1)
        encoder.setBuffer(positions, offset: 0, index: 2)
        encoder.setBuffer(normals, offset: 0, index: 3)
        encoder.setBuffer(texcoords, offset: 0, index: 4)
        encoder.setBuffer(triangleIndices, offset: 0, index: 5)
        triangles.bind(encoder: encoder, firstBuffer: 6, placeholder: placeholder)
        BaseGPUPointsNode.dispatchPerPoint(encoder, pipeline: pipelines[1], count: count)
        encoder.endEncoding()

        let positionAttribute = PublishedAttribute(adopting: positions, layout: AttributeLayout(scalar: .float32, components: 3, byteOffset: 0, byteStride: 16), count: count)
        let normalAttribute = PublishedAttribute(adopting: normals, layout: AttributeLayout(scalar: .float32, components: 3, byteOffset: 0, byteStride: 16), count: count)
        let texcoordAttribute = PublishedAttribute(adopting: texcoords, layout: AttributeLayout(scalar: .float32, components: 2, byteOffset: 0, byteStride: 8), count: count)
        let triangleAttribute = PublishedAttribute(adopting: triangleIndices, layout: AttributeLayout(scalar: .int32, components: 1, byteOffset: 0, byteStride: 4), count: count)

        outputPoints.send(try Satin.Points(attributes: [(.position, positionAttribute), (.normal, normalAttribute), (.texcoord, texcoordAttribute)],
                                           topology: .implicit, bounds: .unknown), force: true)
        try outputPositions.sendStream(attribute: positionAttribute, count: .known(count))
        try outputNormals.sendStream(attribute: normalAttribute, count: .known(count))
        try outputTexcoords.sendStream(attribute: texcoordAttribute, count: .known(count))
        try outputTriangleIndices.sendStream(attribute: triangleAttribute, count: .known(count))
    }

    // MARK: Scan

    static let scanBlock = 1024

    /// The block totals for each level of a scan of `count` elements, allocated before the encoder
    /// opens so a failed allocation can't leave it open.
    static func makeScanScratch(count: Int, allocator: GPUAllocator) throws -> [MTLBuffer]
    {
        var scratch: [MTLBuffer] = []
        var remaining = count
        repeat
        {
            let groups = (remaining + scanBlock - 1) / scanBlock
            scratch.append(try allocator.makeBuffer(length: max(groups, 1) * 4, memoryClass: .gpuOnly, label: "Points On Geometry Scan"))
            remaining = groups
        } while remaining > 1
        return scratch
    }

    /// Inclusive prefix sum of `count` floats in `buffer`, in place: per block of 1024, then the
    /// blocks' totals scanned the same way (recursively), then each block's offset added back.
    /// `scratch` holds the block totals for each level, from `makeScanScratch`.
    static func encodeInclusiveScan(_ buffer: MTLBuffer, count: Int, scratch: ArraySlice<MTLBuffer>,
                                    encoder: MTLComputeCommandEncoder,
                                    scan: MTLComputePipelineState, addOffsets: MTLComputePipelineState)
    {
        guard let sums = scratch.first else { return }
        let groups = (count + scanBlock - 1) / scanBlock
        var length = UInt32(count)
        let threadgroup = MTLSize(width: 256, height: 1, depth: 1)

        encoder.setComputePipelineState(scan)
        encoder.setBuffer(buffer, offset: 0, index: 0)
        encoder.setBuffer(sums, offset: 0, index: 1)
        encoder.setBytes(&length, length: 4, index: 2)
        encoder.dispatchThreadgroups(MTLSize(width: groups, height: 1, depth: 1), threadsPerThreadgroup: threadgroup)

        guard groups > 1 else { return }
        encodeInclusiveScan(sums, count: groups, scratch: scratch.dropFirst(), encoder: encoder, scan: scan, addOffsets: addOffsets)

        encoder.setComputePipelineState(addOffsets)
        encoder.setBuffer(buffer, offset: 0, index: 0)
        encoder.setBuffer(sums, offset: 0, index: 1)
        encoder.setBytes(&length, length: 4, index: 2)
        encoder.dispatchThreadgroups(MTLSize(width: groups, height: 1, depth: 1), threadsPerThreadgroup: threadgroup)
    }

    // MARK: Kernels

    private struct Uniforms
    {
        var transform: simd_float4x4
        var normalMatrix: simd_float3x3
        var count: UInt32
        var triangleCapacity: UInt32
        var seed: UInt32
        var reserved: UInt32 = 0
    }

    private static let functionNames = ["pointsOnGeometryAreas", "pointsOnGeometrySample", "pointsOnGeometryScan", "pointsOnGeometryAddOffsets"]

    private static let kernelSource = """
    #include <metal_stdlib>
    using namespace metal;

    \(StreamKernel.preamble)

    \(GeometryTriangles.source)

    \(StreamOperationKernel.hashHelpers)

    struct PointsOnGeometryUniforms {
        float4x4 transform;
        float3x3 normalMatrix;
        uint count;
        uint triangleCapacity;
        uint seed;
        uint reserved;
    };

    /// Each triangle's area where it's placed; 0 past the live triangles or for an invalid one.
    kernel void pointsOnGeometryAreas(constant PointsOnGeometryUniforms &uniforms [[buffer(0)]],
                                      device float *areas [[buffer(1)]],
    \(GeometryTriangles.parameters(firstBuffer: 2))
                                      uint t [[thread_position_in_grid]]) {
        if (t >= uniforms.triangleCapacity) { return; }
    \(GeometryTriangles.initializer(name: "geometry"))
        uint3 v;
        float area = 0.0;
        if (t < geometry.triangleCount() && geometry.triangle(t, v)) {
            const float3 a = (uniforms.transform * float4(geometry.position(v.x), 1.0)).xyz;
            const float3 b = (uniforms.transform * float4(geometry.position(v.y), 1.0)).xyz;
            const float3 c = (uniforms.transform * float4(geometry.position(v.z), 1.0)).xyz;
            area = 0.5 * length(cross(b - a, c - a));
            if (!isfinite(area)) { area = 0.0; }
        }
        areas[t] = area;
    }

    /// Inclusive scan of 1024 floats per threadgroup (256 threads × 4), in place; the block's total to `sums`.
    kernel void pointsOnGeometryScan(device float *data [[buffer(0)]],
                                     device float *sums [[buffer(1)]],
                                     constant uint &length [[buffer(2)]],
                                     uint group [[threadgroup_position_in_grid]],
                                     uint t [[thread_index_in_threadgroup]],
                                     uint lane [[thread_index_in_simdgroup]],
                                     uint simdGroup [[simdgroup_index_in_threadgroup]],
                                     uint simdWidth [[threads_per_simdgroup]]) {
        threadgroup float simdTotals[32];
        const uint base = group * 1024 + t * 4;
        float items[4];
        float sum = 0.0;
        for (uint i = 0; i < 4; ++i) {
            items[i] = base + i < length ? data[base + i] : 0.0;
            sum += items[i];
        }

        const float prefix = simd_prefix_exclusive_sum(sum);
        if (lane == simdWidth - 1) { simdTotals[simdGroup] = prefix + sum; }
        threadgroup_barrier(mem_flags::mem_threadgroup);
        if (simdGroup == 0) {
            const uint groups = (256 + simdWidth - 1) / simdWidth;
            const float total = lane < groups ? simdTotals[lane] : 0.0;
            const float offset = simd_prefix_exclusive_sum(total);
            if (lane < groups) { simdTotals[lane] = offset; }
        }
        threadgroup_barrier(mem_flags::mem_threadgroup);

        float running = simdTotals[simdGroup] + prefix;
        for (uint i = 0; i < 4; ++i) {
            running += items[i];
            if (base + i < length) { data[base + i] = running; }
        }
        if (t == 255) { sums[group] = running; }
    }

    /// Adds the scanned totals of the blocks before each block.
    kernel void pointsOnGeometryAddOffsets(device float *data [[buffer(0)]],
                                           device const float *sums [[buffer(1)]],
                                           constant uint &length [[buffer(2)]],
                                           uint group [[threadgroup_position_in_grid]],
                                           uint t [[thread_index_in_threadgroup]]) {
        if (group == 0) { return; }
        const float offset = sums[group - 1];
        const uint base = group * 1024 + t * 4;
        for (uint i = 0; i < 4; ++i) {
            if (base + i < length) { data[base + i] += offset; }
        }
    }

    kernel void pointsOnGeometrySample(constant PointsOnGeometryUniforms &uniforms [[buffer(0)]],
                                       device const float *cumulativeAreas [[buffer(1)]],
                                       device float4 *positions [[buffer(2)]],
                                       device float4 *normals [[buffer(3)]],
                                       device float2 *texcoords [[buffer(4)]],
                                       device int *triangleIndices [[buffer(5)]],
    \(GeometryTriangles.parameters(firstBuffer: 6))
                                       uint id [[thread_position_in_grid]]) {
        if (id >= uniforms.count) { return; }
    \(GeometryTriangles.initializer(name: "geometry"))

        const uint triangleCount = min(geometry.triangleCount(), uniforms.triangleCapacity);
        const float total = triangleCount > 0 ? cumulativeAreas[triangleCount - 1] : 0.0;
        if (!(total > 0.0)) {
            positions[id] = float4(0.0);
            normals[id] = float4(0.0, 0.0, 1.0, 0.0);
            texcoords[id] = float2(0.0);
            triangleIndices[id] = -1;
            return;
        }

        // Three independent numbers per point, from its index and the seed.
        const uint h0 = fabricHash(id ^ fabricHash(uniforms.seed));
        const uint h1 = fabricHash(h0);
        const uint h2 = fabricHash(h1);

        // The first triangle whose running area passes a uniform pick: area-weighted.
        const float pick = fabricUnit(h0) * total;
        uint low = 0, high = triangleCount - 1;
        while (low < high) {
            const uint middle = (low + high) / 2;
            if (cumulativeAreas[middle] > pick) { high = middle; } else { low = middle + 1; }
        }
        const uint t = low;

        uint3 v;
        if (!geometry.triangle(t, v)) { v = uint3(0); }

        // Uniform over the triangle: √u keeps points from bunching at a corner.
        const float s = sqrt(fabricUnit(h1));
        const float r = fabricUnit(h2);
        const float3 weights = float3(1.0 - s, s * (1.0 - r), s * r);

        const float3 a = geometry.position(v.x), b = geometry.position(v.y), c = geometry.position(v.z);
        const float3 local = weights.x * a + weights.y * b + weights.z * c;
        positions[id] = float4((uniforms.transform * float4(local, 1.0)).xyz, 0.0);

        float3 normal;
        if (geometry.hasNormals) {
            normal = uniforms.normalMatrix * (weights.x * geometry.normal(v.x) + weights.y * geometry.normal(v.y) + weights.z * geometry.normal(v.z));
        } else {
            const float3 wa = (uniforms.transform * float4(a, 1.0)).xyz;
            const float3 wb = (uniforms.transform * float4(b, 1.0)).xyz;
            const float3 wc = (uniforms.transform * float4(c, 1.0)).xyz;
            normal = cross(wb - wa, wc - wa);
        }
        const float normalLength = length(normal);
        normals[id] = float4(normalLength > 0.0 ? normal / normalLength : float3(0.0, 0.0, 1.0), 0.0);

        texcoords[id] = weights.x * geometry.texcoord(v.x) + weights.y * geometry.texcoord(v.y) + weights.z * geometry.texcoord(v.z);
        triangleIndices[id] = int(t);
    }
    """
}
