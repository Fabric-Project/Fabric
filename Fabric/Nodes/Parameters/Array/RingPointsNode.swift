//
//  RingPointsNode.swift
//  Fabric
//

import Foundation
import Satin
import simd
import Metal

public class RingPointsNode : Node
{
    public override class var name: String { "Ring Points" }
    public override class var nodeType: Node.NodeType { .Parameter(parameterType: .Array) }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String { "Generates N points evenly spaced around a ring or arc. Closed distributes points so the first and last don't coincide. Open is endpoint-inclusive: the first and last points sit at the arc's ends (a single point sits at θ=0). The Orientation quaternion rotates a canonical local frame (ring lies in local XY, θ=0 along local +X, normal +Z) into world space. Identity orientation places the ring in the XY plane." }

    override public class func registerPorts(context: Context) -> [(name: String, port: Port)] {
        let ports = super.registerPorts(context: context)

        return ports +
        [
            ("inputCount", ParameterPort(parameter: IntParameter("Count", 6, 0, StreamElementCount.fieldMaximum, .inputfield, "Number of points to emit"))),
            ("inputRadius", ParameterPort(parameter: FloatParameter("Radius", 1.0, 0.0, 1000.0, .inputfield, "Distance from ring centre"))),
            ("inputArcDegrees", ParameterPort(parameter: FloatParameter("Arc (degrees)", 360.0, 0.0, 360.0, .inputfield, "Angular sweep. 360 gives a full ring."))),
            ("inputClosed", ParameterPort(parameter: BoolParameter("Closed", true, .toggle, "Closed loop (first/last points don't coincide; continuous as Arc animates) vs open arc (endpoint-inclusive, points sit on the arc's ends)"))),
            ("inputOrientation", ParameterPort(parameter: Float4Parameter("Up Orientation", simd_float4(0, 0, 0, 1), .inputfield, "Quaternion rotating the canonical frame (ring in local XY, +X=θ=0, +Z=normal) into world space. Same format as the Look At node's Up Orientation, so one source can drive both."))),
            ("outputPositions", NodePort<ContiguousArray<simd_float3>>(name: "Positions", kind: .Outlet, description: "Array of per-point world-space positions")),
        ]
    }

    public var inputCount: ParameterPort<Int> { port(named: "inputCount") }
    public var inputRadius: ParameterPort<Float> { port(named: "inputRadius") }
    public var inputArcDegrees: ParameterPort<Float> { port(named: "inputArcDegrees") }
    public var inputClosed: ParameterPort<Bool> { port(named: "inputClosed") }
    public var inputOrientation: ParameterPort<simd_float4> { port(named: "inputOrientation") }
    public var outputPositions: NodePort<ContiguousArray<simd_float3>> { port(named: "outputPositions") }

    private var elementCount = StreamElementCount()

    override public func deriveStatuses() -> [NodeStatus] { elementCount.status.map { [$0] } ?? [] }

    public override func execute(renderer: GraphRenderer,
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
        guard count > 0 else {
            self.outputPositions.send(ContiguousArray<simd_float3>())
            return
        }

        let radius = max(0.0, self.inputRadius.value ?? 1.0)
        let arcRadians = (self.inputArcDegrees.value ?? 360.0) * Float.pi / 180.0
        let closed = self.inputClosed.value ?? true
        let orientation = simd_quatf(vector: self.inputOrientation.value ?? simd_float4(0, 0, 0, 1)).normalized

        self.outputPositions.send(PointLayout.ringPositions(count: count, radius: radius, arcRadians: arcRadians,
                                                            closed: closed, orientation: orientation))
    }
}
