//
//  PointsLineNode.swift
//  Fabric
//

import Foundation
import Satin
import simd
import Metal

/// Points evenly spaced along a straight line, as one stroke, for Points to
/// Line Geometry or Points to Sweep Geometry to follow. Line Points gives the
/// same positions as an array.
public final class PointsLineNode: Node
{
    override public class var name: String { "Points Line" }
    override public class var nodeType: Node.NodeType { .Points }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String { "Makes Count points evenly spaced along a line Spread long, as one stroke, for Points to Line Geometry or Points to Sweep Geometry to follow. The first and last points sit at the ends; a single point sits at the centre. Up Orientation turns the line, which runs along local +X, into place; every point's normal is local +Z. Built on the CPU when an input changes. Line Points gives the same positions as an array." }

    override public class func registerPorts(context: Context) -> [(name: String, port: Port)]
    {
        super.registerPorts(context: context) + [
            ("inputCount", ParameterPort(parameter: IntParameter("Count", 6, 0, StreamElementCount.fieldMaximum, .inputfield, "Number of points"))),
            ("inputSpread", ParameterPort(parameter: FloatParameter("Spread", 1.0, 0.0, 1000.0, .inputfield, "Length of the line, end to end"))),
            ("inputOrientation", ParameterPort(parameter: Float4Parameter("Up Orientation", simd_float4(0, 0, 0, 1), .inputfield, "Quaternion turning the line, along local +X, into place. Same format as the Look At node's Up Orientation, so one source can drive both."))),
            ("outputPoints", NodePort<Satin.Points>(name: "Points", kind: .Outlet, description: "The points along the line, in order, with normals")),
        ]
    }

    public var inputCount: ParameterPort<Int> { port(named: "inputCount") }
    public var inputSpread: ParameterPort<Float> { port(named: "inputSpread") }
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
            || self.inputSpread.valueDidChange
            || self.inputOrientation.valueDidChange
        else { return }

        let count = elementCount.capped(self.inputCount.value ?? 0, stride: MemoryLayout<simd_float3>.stride, device: context.device, node: self)
        let spread = max(0.0, self.inputSpread.value ?? 1.0)
        let orientation = simd_quatf(vector: self.inputOrientation.value ?? simd_float4(0, 0, 0, 1)).normalized

        let positions = PointLayout.linePositions(count: count, spread: spread, orientation: orientation)
        let points = try PointLayout.points(positions: positions,
                                            normal: PointLayout.normal(orientation: orientation),
                                            strokeStarts: nil,
                                            allocator: self.context.gpuAllocator,
                                            label: "Points Line")
        self.outputPoints.send(points, force: true)
    }
}
