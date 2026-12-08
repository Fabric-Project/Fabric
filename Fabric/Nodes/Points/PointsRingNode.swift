//
//  PointsRingNode.swift
//  Fabric
//

import Foundation
import Satin
import simd
import Metal

/// Points around a ring or arc, as one stroke, for Points to Line Geometry or
/// Points to Sweep Geometry to follow, or, with Z dropped, as a sweep's
/// profile. Ring Points gives the same positions as an array.
public final class PointsRingNode: Node
{
    override public class var name: String { "Points Ring" }
    override public class var nodeType: Node.NodeType { .Points }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String { "Makes Count points around a ring or arc of Radius, as one stroke, for Points to Line Geometry or Points to Sweep Geometry to follow. Closed spaces the points evenly and repeats the first at the end, which those nodes read as a closed loop. Open puts the first and last points at the arc's ends. Up Orientation turns the ring, in local XY with 0° along +X, into place; every point's normal is local +Z. Unturned, its X and Y make a sweep's profile. Built on the CPU when an input changes. Ring Points gives the same positions as an array." }

    override public class func registerPorts(context: Context) -> [(name: String, port: Port)]
    {
        super.registerPorts(context: context) + [
            ("inputCount", ParameterPort(parameter: IntParameter("Count", 32, 0, StreamElementCount.fieldMaximum, .inputfield, "Number of points around the ring, not counting a closed ring's repeated first point"))),
            ("inputRadius", ParameterPort(parameter: FloatParameter("Radius", 1.0, 0.0, 1000.0, .inputfield, "Distance from the ring's centre"))),
            ("inputArcDegrees", ParameterPort(parameter: FloatParameter("Arc (degrees)", 360.0, 0.0, 360.0, .inputfield, "Angle the points span. 360 gives a full ring."))),
            ("inputClosed", ParameterPort(parameter: BoolParameter("Closed", true, .toggle, "Closed spaces the points evenly and repeats the first at the end, closing the loop. Open puts the first and last points at the arc's ends."))),
            ("inputOrientation", ParameterPort(parameter: Float4Parameter("Up Orientation", simd_float4(0, 0, 0, 1), .inputfield, "Quaternion turning the ring, in local XY with +Z its normal, into place. Same format as the Look At node's Up Orientation, so one source can drive both."))),
            ("outputPoints", NodePort<Satin.Points>(name: "Points", kind: .Outlet, description: "The points around the ring, in order, with normals")),
        ]
    }

    public var inputCount: ParameterPort<Int> { port(named: "inputCount") }
    public var inputRadius: ParameterPort<Float> { port(named: "inputRadius") }
    public var inputArcDegrees: ParameterPort<Float> { port(named: "inputArcDegrees") }
    public var inputClosed: ParameterPort<Bool> { port(named: "inputClosed") }
    public var inputOrientation: ParameterPort<simd_float4> { port(named: "inputOrientation") }
    public var outputPoints: NodePort<Satin.Points> { port(named: "outputPoints") }

    private var elementCount = StreamElementCount()

    override public func deriveStatuses() -> [NodeStatus] { elementCount.status.map { [$0] } ?? [] }

    override public func execute(renderer: GraphRenderer,
                                 executionInfo: GraphExecutionInfo,
                                 renderPassDescriptor: MTLRenderPassDescriptor,
                                 commandBuffer: MTLCommandBuffer)
    throws
    {
        guard self.inputCount.valueDidChange
            || self.inputRadius.valueDidChange
            || self.inputArcDegrees.valueDidChange
            || self.inputClosed.valueDidChange
            || self.inputOrientation.valueDidChange
        else { return }

        let count = elementCount.capped(self.inputCount.value ?? 0, stride: MemoryLayout<simd_float3>.stride, device: context.device, node: self)
        let radius = max(0.0, self.inputRadius.value ?? 1.0)
        let arcRadians = (self.inputArcDegrees.value ?? 360.0) * Float.pi / 180.0
        let closed = self.inputClosed.value ?? true
        let orientation = simd_quatf(vector: self.inputOrientation.value ?? simd_float4(0, 0, 0, 1)).normalized

        var positions = PointLayout.ringPositions(count: count, radius: radius, arcRadians: arcRadians,
                                                  closed: closed, orientation: orientation)

        // A stroke whose last point repeats its first is a closed loop to
        // Points to Line and Points to Sweep Geometry.
        if closed, let first = positions.first, positions.count > 1
        {
            positions.append(first)
        }

        let points = try PointLayout.points(positions: positions,
                                            normal: PointLayout.normal(orientation: orientation),
                                            strokeStarts: nil,
                                            allocator: self.context.gpuAllocator,
                                            label: "Points Ring")
        self.outputPoints.send(points, force: true)
    }
}
