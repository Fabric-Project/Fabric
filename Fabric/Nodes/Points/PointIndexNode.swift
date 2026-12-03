//
//  PointIndexNode.swift
//  Fabric
//

import Foundation
import Satin
import Metal
import simd

/// Each point's index, as streams matched to the points: Index counts 0, 1, 2…, and Fraction runs
/// from 0 at the first point to 1 at the last. Points a GPU pass counted give streams that carry that
/// count, and Fraction spans only the points it counted.
public final class PointIndexNode: Node
{
    override public class var name: String { "Points Index" }
    override public class var nodeType: Node.NodeType { .Streams }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String { "Each point's index as a stream, one element per point: Index counts 0, 1, 2…, and Fraction runs from 0 at the first point to 1 at the last. Feed them to Stream Math, Stream Noise or Points Set Attribute, to color or size points by where they are in order." }

    override public class func registerPorts(context: Context) -> [(name: String, port: Port)]
    {
        super.registerPorts(context: context) + [
            ("inputPoints", NodePort<Satin.Points>(name: "Points", kind: .Inlet, description: "The points to number")),
            ("outputIndex", NodePort<GPUStream<Float>>(name: "Index", kind: .Outlet, description: "Each point's index: 0, 1, 2…")),
            ("outputFraction", NodePort<GPUStream<Float>>(name: "Fraction", kind: .Outlet, description: "Each point's place from 0 at the first to 1 at the last")),
        ]
    }

    public var inputPoints: NodePort<Satin.Points> { port(named: "inputPoints") }
    public var outputIndex: NodePort<GPUStream<Float>> { port(named: "outputIndex") }
    public var outputFraction: NodePort<GPUStream<Float>> { port(named: "outputFraction") }

    private let kernel = ComputeKernel()

    /// The streams last made for a CPU-known count: the same count gives the same streams, so
    /// points that change every frame but keep their count cost nothing here.
    private var knownCount: Int?
    private var knownIndex: PublishedAttribute?
    private var knownFraction: PublishedAttribute?

    override public func enableExecution(renderer: GraphRenderer) throws
    {
        kernel.compile(source: Self.kernelSource, functionNames: ["pointIndexKernel"], device: context.device)
        invalidatePresentation()
        try super.enableExecution(renderer: renderer)
    }

    override public func disableExecution(renderer: GraphRenderer) throws
    {
        kernel.release()
        knownCount = nil
        knownIndex = nil
        knownFraction = nil
        try super.disableExecution(renderer: renderer)
    }

    override public func deriveStatuses() -> [NodeStatus]
    {
        kernel.failure.map { [NodeStatus.error($0)] } ?? []
    }

    override public func execute(renderer: GraphRenderer,
                                 executionInfo: GraphExecutionInfo,
                                 renderPassDescriptor: MTLRenderPassDescriptor,
                                 commandBuffer: MTLCommandBuffer) throws
    {
        guard inputPoints.valueDidChange else { return }

        guard let points = inputPoints.value else
        {
            outputIndex.send(nil)
            outputFraction.send(nil)
            return
        }

        let count: GPUStreamCount = points.drawArguments.map { .gpu($0, capacity: points.count) } ?? .known(points.count)

        if case .known(let known) = count, known == knownCount, let knownIndex, let knownFraction
        {
            try send(index: knownIndex, fraction: knownFraction, count: count)
            return
        }

        guard let pipeline = kernel.pipelines?.first else
        {
            outputIndex.send(nil)
            outputFraction.send(nil)
            return
        }

        let capacity = points.count
        let allocator = context.gpuAllocator
        let length = max(capacity, 1) * MemoryLayout<Float>.stride
        let indices = try allocator.makeBuffer(length: length, memoryClass: .gpuOnly, label: "Points Index")
        let fractions = try allocator.makeBuffer(length: length, memoryClass: .gpuOnly, label: "Point Fraction")

        guard let encoder = commandBuffer.makeComputeCommandEncoder() else
        {
            throw FabricError(.execution(.gpu), severity: .recoverable, message: "Unable to encode Points Index")
        }
        encoder.label = "Points Index"
        var uniforms = PointIndexUniforms(capacity: UInt32(capacity), hasGPUCount: points.drawArguments == nil ? 0 : 1)
        encoder.setBytes(&uniforms, length: MemoryLayout<PointIndexUniforms>.stride, index: 0)
        if let arguments = points.drawArguments
        {
            encoder.setBuffer(arguments.buffer, offset: arguments.offset, index: 1)
        }
        else
        {
            // Never read without a GPU count.
            encoder.setBuffer(indices, offset: 0, index: 1)
        }
        encoder.setBuffer(indices, offset: 0, index: 2)
        encoder.setBuffer(fractions, offset: 0, index: 3)
        if capacity > 0
        {
            BaseGPUPointsNode.dispatchPerPoint(encoder, pipeline: pipeline, count: capacity)
        }
        encoder.endEncoding()

        let layout = AttributeLayout(scalar: .float32, components: 1, byteOffset: 0, byteStride: MemoryLayout<Float>.stride)
        let index = PublishedAttribute(adopting: indices, layout: layout, count: capacity)
        let fraction = PublishedAttribute(adopting: fractions, layout: layout, count: capacity)
        if case .known(let known) = count
        {
            knownCount = known
            knownIndex = index
            knownFraction = fraction
        }
        else
        {
            knownCount = nil
            knownIndex = nil
            knownFraction = nil
        }
        try send(index: index, fraction: fraction, count: count)
    }

    private func send(index: PublishedAttribute, fraction: PublishedAttribute, count: GPUStreamCount) throws
    {
        try outputIndex.sendStream(attribute: index, count: count)
        try outputFraction.sendStream(attribute: fraction, count: count)
    }

    private struct PointIndexUniforms
    {
        var capacity: UInt32
        var hasGPUCount: UInt32
    }

    static let kernelSource = """
    #include <metal_stdlib>
    using namespace metal;

    struct PointIndexUniforms {
        uint capacity;
        uint hasGPUCount;
    };

    kernel void pointIndexKernel(constant PointIndexUniforms &uniforms [[buffer(0)]],
                                 device const uint *gpuCount [[buffer(1)]],
                                 device float *indices [[buffer(2)]],
                                 device float *fractions [[buffer(3)]],
                                 uint id [[thread_position_in_grid]]) {
        if (id >= uniforms.capacity) { return; }
        // Fraction spans the points drawn: all of them, or as many as a GPU pass counted.
        const uint live = uniforms.hasGPUCount != 0 ? min(gpuCount[0], uniforms.capacity) : uniforms.capacity;
        indices[id] = float(id);
        fractions[id] = live > 1 ? min(float(id) / float(live - 1), 1.0) : 0.0;
    }
    """
}
