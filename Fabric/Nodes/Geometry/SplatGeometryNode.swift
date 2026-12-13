//
//  SplatGeometryNode.swift
//  Fabric
//

import Foundation
import Metal
import Satin

/// Draws splat Points as one instanced quad per splat, for the Gaussian Splat Material. Unlike
/// Geometry Compose's point sprites, quads have no size cap and follow each splat's 2D axes, so
/// close-up and elongated splats draw whole with less overdraw. The Points' attributes are bound
/// as they are, without copying.
public final class SplatGeometryNode: BaseGeometryNode
{
    override public class var name: String { "Splat Geometry" }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeDescription: String
    {
        "Draws splat Points as one camera-facing quad per splat for the Gaussian Splat Material, with no size limit, in the order Order gives: wire Points Sort's Order to draw back to front. Geometry Compose with the Point primitive also works, with the order as its Connectivity, but caps splats at 511 pixels."
    }

    override public class func registerPorts() -> [(name: String, port: Port)]
    {
        [
            ("inputPoints", NodePort<Satin.Points>(name: "Points", kind: .Inlet, description: "The splats to draw, from Gaussian Splat Loader")),
            ("inputOrder", NodePort<GPUStream<Int>>(name: "Order", kind: .Inlet, description: "The order to draw the splats in, such as Points Sort's; unwired, their stored order")),
        ] + super.registerPorts()
    }

    public var inputPoints: NodePort<Satin.Points> { port(named: "inputPoints") }
    public var inputOrder: NodePort<GPUStream<Int>> { port(named: "inputOrder") }

    override public var geometry: Geometry { _geometry }

    private lazy var _geometry = SplatQuadGeometry(context: self.context)
    private var argumentsEncoder: SplatQuadArgumentsEncoder?
    /// Reported through `deriveStatuses()`; the editor refreshes on a change.
    private var geometryStatuses: [NodeStatus] = []
    {
        didSet { if geometryStatuses != oldValue { invalidatePresentation() } }
    }

    override public func deriveStatuses() -> [NodeStatus] { geometryStatuses }

    override public func execute(renderer: GraphRenderer,
                                 executionInfo: GraphExecutionInfo,
                                 renderPassDescriptor: MTLRenderPassDescriptor,
                                 commandBuffer: MTLCommandBuffer) throws
    {
        var shouldOutput = evaluate(geometry: geometry, atTime: executionInfo.timing.time)

        guard let points = inputPoints.value else
        {
            if inputPoints.valueDidChange
            {
                _geometry.splatCount = .none
                geometryStatuses = []
                outputGeometry.send(nil, force: true)
            }
            return
        }

        if inputPoints.valueDidChange || inputOrder.valueDidChange
        {
            var drawn = points
            geometryStatuses = []
            if let order = inputOrder.value
            {
                let layout = order.attribute.layout
                if order.count.capacity == points.count, layout.byteStride == 4
                {
                    // The same buffer, read by the material as its uint order: nothing is copied.
                    let relabelled = PublishedAttribute(adopting: order.attribute.buffer,
                                                        layout: AttributeLayout(scalar: .uint32, components: 1, byteOffset: layout.byteOffset, byteStride: 4),
                                                        count: order.attribute.count)
                    drawn = try Self.points(points, withOrder: relabelled)
                }
                else
                {
                    geometryStatuses = [.warning("Order needs one packed index per splat; the splats draw in their stored order")]
                }
            }
            _geometry.setPoints(drawn)
            // Nothing until the new count exists: a failure below mustn't leave the old points' count.
            _geometry.splatCount = .none
            _geometry.splatCount = try splatCount(of: drawn, commandBuffer: commandBuffer)
            shouldOutput = true
        }

        if shouldOutput
        {
            outputGeometry.send(geometry, force: true)
        }
    }

    /// `points` with `order` as their order attribute, found by name, replacing any order they had.
    /// Every other attribute, SH included, carries over as it is: the order only changes which
    /// splat each draw visits, so nothing needs to move.
    static func points(_ points: Satin.Points, withOrder order: PublishedAttribute) throws -> Satin.Points
    {
        var attributes: [(AttributeName, PublishedAttribute)] = points.attributes.filter { $0.key != SplatPoints.orderKey }.map { ($0.key, $0.attribute) }
        attributes.append((SplatPoints.orderKey, order))
        return try Satin.Points(attributes: attributes, bounds: points.bounds, drawArguments: points.drawArguments)
    }

    /// The CPU count, or, for points a GPU pass counted, that count turned into an instanced draw
    /// on the GPU: `Points.count` is then only their capacity.
    private func splatCount(of points: Satin.Points, commandBuffer: MTLCommandBuffer) throws -> SplatQuadGeometry.SplatCount
    {
        guard let drawArguments = points.drawArguments else { return .known(points.count) }

        if argumentsEncoder == nil { argumentsEncoder = try SplatQuadArgumentsEncoder(device: context.device) }
        guard let argumentsEncoder else { return .none }
        let buffer = try argumentsEncoder.encode(commandBuffer: commandBuffer, source: drawArguments,
                                                 capacity: points.count, allocator: context.gpuAllocator)
        return .gpu(buffer: buffer, offset: 0)
    }
}
