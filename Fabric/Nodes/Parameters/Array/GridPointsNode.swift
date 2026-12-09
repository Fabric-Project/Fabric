//
//  GridPointsNode.swift
//  Fabric
//

import Foundation
import Satin
import simd
import Metal

public class GridPointsNode : Node
{
    public override class var name: String { "Grid Points" }
    public override class var nodeType: Node.NodeType { .Parameter(parameterType: .Array) }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String { "Generates cols x rows points on a grid, centred on the origin, in row-major order (row 0 first). The Orientation quaternion rotates a canonical local frame (columns along local +X, rows along local +Y, normal +Z) into world space. Identity orientation places the grid in the XY plane." }

    override public class func registerPorts(context: Context) -> [(name: String, port: Port)] {
        let ports = super.registerPorts(context: context)

        return ports +
        [
            ("inputColumns", ParameterPort(parameter: IntParameter("Columns", 4, 0, StreamElementCount.fieldMaximum, .inputfield, "Number of columns"))),
            ("inputRows", ParameterPort(parameter: IntParameter("Rows", 4, 0, StreamElementCount.fieldMaximum, .inputfield, "Number of rows"))),
            ("inputColumnSpacing", ParameterPort(parameter: FloatParameter("Column Spacing", 1.0, 0.0, 1000.0, .inputfield, "Distance between adjacent columns"))),
            ("inputRowSpacing", ParameterPort(parameter: FloatParameter("Row Spacing", 1.0, 0.0, 1000.0, .inputfield, "Distance between adjacent rows"))),
            ("inputOrientation", ParameterPort(parameter: Float4Parameter("Up Orientation", simd_float4(0, 0, 0, 1), .inputfield, "Quaternion rotating the canonical frame (+X=cols, +Y=rows, +Z=normal) into world space. Same format as the Look At node's Up Orientation, so one source can drive both."))),
            ("outputPositions", NodePort<ContiguousArray<simd_float3>>(name: "Positions", kind: .Outlet, description: "Array of cols*rows per-point world-space positions, row-major")),
        ]
    }

    public var inputColumns: ParameterPort<Int> { port(named: "inputColumns") }
    public var inputRows: ParameterPort<Int> { port(named: "inputRows") }
    public var inputColumnSpacing: ParameterPort<Float> { port(named: "inputColumnSpacing") }
    public var inputRowSpacing: ParameterPort<Float> { port(named: "inputRowSpacing") }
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
        guard self.inputColumns.valueDidChange
            || self.inputRows.valueDidChange
            || self.inputColumnSpacing.valueDidChange
            || self.inputRowSpacing.valueDidChange
            || self.inputOrientation.valueDidChange
        else { return }

        let (cols, rows) = elementCount.cappedGrid(columns: self.inputColumns.value ?? 0, rows: self.inputRows.value ?? 0,
                                                       stride: MemoryLayout<simd_float3>.stride, device: context.device, node: self)
        let count = cols * rows
        guard count > 0 else {
            self.outputPositions.send(ContiguousArray<simd_float3>())
            return
        }

        let columnSpacing = max(0.0, self.inputColumnSpacing.value ?? 1.0)
        let rowSpacing = max(0.0, self.inputRowSpacing.value ?? 1.0)
        let orientation = simd_quatf(vector: self.inputOrientation.value ?? simd_float4(0, 0, 0, 1)).normalized

        self.outputPositions.send(PointLayout.gridPositions(columns: cols, rows: rows,
                                                            columnSpacing: columnSpacing, rowSpacing: rowSpacing,
                                                            orientation: orientation))
    }
}
