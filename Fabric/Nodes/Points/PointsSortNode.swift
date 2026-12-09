//
//  PointsSortNode.swift
//  Fabric
//

import Foundation
import Metal
import Satin
import simd

/// Orders points by their distance or view depth from a camera, on the GPU, and outputs the order:
/// the points' indices, an Index Stream, with nothing copied. Wire it into Geometry Compose's
/// Connectivity to draw the points in that order, back to front for blending or front to back for
/// depth testing; or into Points Gather to move every attribute into that order.
public final class PointsSortNode: Node
{
    override public class var name: String { "Points Sort" }
    override public class var nodeType: Node.NodeType { .Points }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String { "Orders points by distance or view depth from a camera on the GPU and outputs the order, their indices, with nothing copied: wire it into Geometry Compose's Connectivity to draw them in that order, or into Points Gather to move every attribute into it. Back to Front draws blended points correctly; Front to Back lets depth testing skip hidden ones. The camera is in the points' own space. Points a GPU pass counted sort only those, first." }

    static let distanceMode = "Distance"
    static let viewDepthMode = "View Depth"
    static let backToFront = "Back to Front"
    static let frontToBack = "Front to Back"

    override public class func registerPorts(context: Context) -> [(name: String, port: Port)]
    {
        super.registerPorts(context: context) + [
            ("inputPoints", NodePort<Satin.Points>(name: "Points", kind: .Inlet, description: "The points to sort")),
            ("inputCameraPosition", ParameterPort(parameter: Float3Parameter("Camera Position", simd_float3(0, 0, 5), .inputfield, "The camera's position, in the points' space"))),
            ("inputCameraOrientation", ParameterPort(parameter: Float4Parameter("Camera Orientation", simd_float4(0, 0, 0, 1), .inputfield, "The camera's rotation as a quaternion x, y, z, w, in the points' space. View Depth only"))),
            ("inputMode", ParameterPort(parameter: StringParameter("Mode", Self.distanceMode, [Self.distanceMode, Self.viewDepthMode], .dropdown,
                                                                   "Distance sorts by distance to the camera, so turning it reorders nothing. View Depth sorts along its view; points behind it sort last"))),
            ("inputOrder", ParameterPort(parameter: StringParameter("Order", Self.backToFront, [Self.backToFront, Self.frontToBack], .dropdown,
                                                                    "Back to Front for blending; Front to Back for depth testing"))),
            ("outputOrder", NodePort<GPUStream<Int>>(name: "Order", kind: .Outlet, description: "The points' indices in sorted order, as Connectivity")),
        ]
    }

    public var inputPoints: NodePort<Satin.Points> { port(named: "inputPoints") }
    public var inputCameraPosition: ParameterPort<simd_float3> { port(named: "inputCameraPosition") }
    public var inputCameraOrientation: ParameterPort<simd_float4> { port(named: "inputCameraOrientation") }
    public var inputMode: ParameterPort<String> { port(named: "inputMode") }
    public var inputOrder: ParameterPort<String> { port(named: "inputOrder") }
    public var outputOrder: NodePort<GPUStream<Int>> { port(named: "outputOrder") }

    private let keyKernel = ComputeKernel()
    private var sorter: GPURadixSort?
    private var sorterFailure: String?
    private var executionStatus: NodeStatus?
    /// Set when the kernels compile, so the next execution sorts even with unchanged inputs.
    private var kernelsChanged = true

    private struct SortPointsUniforms
    {
        var view: simd_float4x4
        var camera: simd_float4
        var capacity: UInt32
        var stride: UInt32
        var offset: UInt32
        var scalar: UInt32
        var hasGPUCount: UInt32
        var mode: UInt32
        var backToFront: UInt32
        var reserved: UInt32 = 0
    }

    /// Compiles the kernels and the sort here, never in `execute`.
    override public func enableExecution(renderer: GraphRenderer) throws
    {
        keyKernel.compile(source: Self.keySource, functionNames: ["sortPointsKeys"], device: context.device)
        do
        {
            sorter = try GPURadixSort(device: context.device)
            sorterFailure = nil
        }
        catch
        {
            sorter = nil
            sorterFailure = "\(error)"
        }
        kernelsChanged = true
        invalidatePresentation()
        try super.enableExecution(renderer: renderer)
    }

    override public func disableExecution(renderer: GraphRenderer) throws
    {
        keyKernel.release()
        sorter = nil
        try super.disableExecution(renderer: renderer)
    }

    override public func deriveStatuses() -> [NodeStatus]
    {
        [keyKernel.failure.map { NodeStatus.error($0) }, sorterFailure.map { NodeStatus.error($0) }, executionStatus].compactMap { $0 }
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
        let kernelsJustChanged = kernelsChanged
        kernelsChanged = false
        let inputsChanged = ports.contains { $0.kind == .Inlet && $0.valueDidChange }
        guard kernelsJustChanged || inputsChanged else { return }

        guard let points = inputPoints.value else
        {
            setExecutionStatus(nil)
            outputOrder.send(nil)
            return
        }
        guard let keyPipeline = keyKernel.pipelines?.first, let sorter else
        {
            outputOrder.send(nil)
            return
        }
        let capacity = points.count
        let position = points.position.layout
        guard capacity <= GPURadixSort.maxCount else
        {
            setExecutionStatus(.error("Points Sort sorts at most \(GPURadixSort.maxCount) points"))
            outputOrder.send(nil)
            return
        }
        guard position.scalar == .float32 || position.scalar == .float16, position.components >= 3,
              position.byteStride % 2 == 0, position.byteOffset % 2 == 0
        else
        {
            setExecutionStatus(.error("Points Sort needs float positions with three components"))
            outputOrder.send(nil)
            return
        }
        setExecutionStatus(nil)

        let count: GPUStreamCount = points.drawArguments.map { .gpu($0, capacity: capacity) } ?? .known(capacity)
        let allocator = context.gpuAllocator
        let order = try allocator.makeBuffer(length: max(capacity, 1) * 4, memoryClass: .gpuOnly, label: "Points Sort Order")
        let orderAttribute = PublishedAttribute(adopting: order, layout: AttributeLayout(scalar: .int32, components: 1, byteOffset: 0, byteStride: 4),
                                                count: capacity)

        if capacity > 0
        {
            let keys = try allocator.makeBuffer(length: capacity * 4, memoryClass: .gpuOnly, label: "Points Sort Keys")
            let cameraPosition = inputCameraPosition.value ?? simd_float3(0, 0, 5)
            let orientation = simd_quatf(vector: inputCameraOrientation.value ?? simd_float4(0, 0, 0, 1)).normalized
            var cameraTransform = simd_float4x4(orientation)
            cameraTransform.columns.3 = simd_float4(cameraPosition, 1)
            var uniforms = SortPointsUniforms(view: cameraTransform.inverse, camera: simd_float4(cameraPosition, 1),
                                              capacity: UInt32(capacity), stride: UInt32(position.byteStride), offset: UInt32(position.byteOffset),
                                              scalar: position.scalar == .float16 ? 1 : 0, hasGPUCount: points.drawArguments == nil ? 0 : 1,
                                              mode: inputMode.value == Self.viewDepthMode ? 1 : 0,
                                              backToFront: inputOrder.value == Self.frontToBack ? 0 : 1)
            guard let encoder = commandBuffer.makeComputeCommandEncoder() else
            {
                throw FabricError(.execution(.gpu), severity: .recoverable, message: "Unable to encode Points Sort")
            }
            encoder.label = "Points Sort Keys"
            encoder.setComputePipelineState(keyPipeline)
            encoder.setBuffer(points.position.buffer, offset: 0, index: 0)
            encoder.setBuffer(keys, offset: 0, index: 1)
            encoder.setBytes(&uniforms, length: MemoryLayout<SortPointsUniforms>.stride, index: 2)
            // Without a GPU count, the positions stand in; the kernel never reads them as one.
            encoder.setBuffer(points.drawArguments?.buffer ?? points.position.buffer, offset: points.drawArguments?.offset ?? 0, index: 3)
            BaseGPUPointsNode.dispatchPerPoint(encoder, pipeline: keyPipeline, count: capacity)
            encoder.endEncoding()

            try sorter.encode(commandBuffer: commandBuffer, keys: keys, count: capacity, output: order)
        }

        outputOrder.send(try GPUStream<Int>(attribute: orderAttribute, count: count), force: true)
    }

    /// One key per point, sorting ascending into the order asked for: the depth's bits (positive
    /// floats order like their bits), inverted for back to front. Points at or behind the camera get
    /// a key just under the largest, so they follow the rest; points past a GPU-written count get
    /// the largest, so, the sort being stable, every counted point comes before them.
    static let keySource = """
    #include <metal_stdlib>
    using namespace metal;

    struct SortPointsUniforms {
        float4x4 view;      // the points' space to the camera's (View Depth)
        float4 camera;      // the camera's position, in the points' space (Distance)
        uint capacity;
        uint stride;
        uint offset;
        uint scalar;        // 0 float32, 1 float16
        uint hasGPUCount;
        uint mode;          // 0 Distance, 1 View Depth
        uint backToFront;
        uint reserved;
    };

    kernel void sortPointsKeys(device const uchar *positions [[buffer(0)]],
                               device uint *keys [[buffer(1)]],
                               constant SortPointsUniforms &u [[buffer(2)]],
                               device const uint *gpuCount [[buffer(3)]],
                               uint id [[thread_position_in_grid]]) {
        if (id >= u.capacity) { return; }
        const uint live = u.hasGPUCount != 0 ? min(gpuCount[0], u.capacity) : u.capacity;
        if (id >= live) { keys[id] = 0xFFFFFFFFu; return; }
        device const uchar *element = positions + u.offset + id * u.stride;
        float3 p;
        if (u.scalar == 1) {
            device const half *h = (device const half *)element;
            p = float3(h[0], h[1], h[2]);
        } else {
            device const float *f = (device const float *)element;
            p = float3(f[0], f[1], f[2]);
        }
        float depth;
        if (u.mode == 0) {
            const float3 d = p - u.camera.xyz;
            depth = dot(d, d);
        } else {
            depth = -(u.view * float4(p, 1.0)).z;
        }
        if (!(depth > 0.0)) { keys[id] = 0xFFFFFFFEu; return; }
        const uint bits = as_type<uint>(depth);
        keys[id] = u.backToFront != 0 ? ~bits : bits;
    }
    """
}
