//
//  PointsGridNode.swift
//  Fabric
//

import Foundation
import Satin
import simd
import Metal

/// Points on a grid, one stroke per row, so Points to Line Geometry draws the
/// rows as separate lines. Grid Points gives the same positions as an array.
public final class PointsGridNode: Node
{
    override public class var name: String { "Points Grid" }
    override public class var nodeType: Node.NodeType { .Points }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String { "Makes Columns × Rows points on a grid centred on the origin, row by row, each row its own stroke, so Points to Line Geometry draws the rows as separate lines. Up Orientation turns the grid, columns along local +X and rows along +Y, into place; every point's normal is local +Z. Built on the CPU when an input changes. Grid Points gives the same positions as an array." }

    override public class func registerPorts(context: Context) -> [(name: String, port: Port)]
    {
        super.registerPorts(context: context) + [
            ("inputColumns", ParameterPort(parameter: IntParameter("Columns", 4, 0, StreamElementCount.fieldMaximum, .inputfield, "Number of columns"))),
            ("inputRows", ParameterPort(parameter: IntParameter("Rows", 4, 0, StreamElementCount.fieldMaximum, .inputfield, "Number of rows"))),
            ("inputColumnSpacing", ParameterPort(parameter: FloatParameter("Column Spacing", 1.0, 0.0, 1000.0, .inputfield, "Distance between neighbouring columns"))),
            ("inputRowSpacing", ParameterPort(parameter: FloatParameter("Row Spacing", 1.0, 0.0, 1000.0, .inputfield, "Distance between neighbouring rows"))),
            ("inputOrientation", ParameterPort(parameter: Float4Parameter("Up Orientation", simd_float4(0, 0, 0, 1), .inputfield, "Quaternion turning the grid, in local XY with +Z its normal, into place. Same format as the Look At node's Up Orientation, so one source can drive both."))),
            ("outputPoints", NodePort<Satin.Points>(name: "Points", kind: .Outlet, description: "The grid's points, row by row, with normals and a stroke starting at each row")),
        ]
    }

    public var inputColumns: ParameterPort<Int> { port(named: "inputColumns") }
    public var inputRows: ParameterPort<Int> { port(named: "inputRows") }
    public var inputColumnSpacing: ParameterPort<Float> { port(named: "inputColumnSpacing") }
    public var inputRowSpacing: ParameterPort<Float> { port(named: "inputRowSpacing") }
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
        guard self.inputColumns.valueDidChange
            || self.inputRows.valueDidChange
            || self.inputColumnSpacing.valueDidChange
            || self.inputRowSpacing.valueDidChange
            || self.inputOrientation.valueDidChange
        else { return }

        let (columns, rows) = elementCount.cappedGrid(columns: self.inputColumns.value ?? 0, rows: self.inputRows.value ?? 0,
                                                          stride: MemoryLayout<simd_float3>.stride, device: context.device, node: self)
        let columnSpacing = max(0.0, self.inputColumnSpacing.value ?? 1.0)
        let rowSpacing = max(0.0, self.inputRowSpacing.value ?? 1.0)
        let orientation = simd_quatf(vector: self.inputOrientation.value ?? simd_float4(0, 0, 0, 1)).normalized

        let positions = PointLayout.gridPositions(columns: columns, rows: rows,
                                                  columnSpacing: columnSpacing, rowSpacing: rowSpacing,
                                                  orientation: orientation)

        // Each row's first point starts a stroke.
        var strokeStarts = ContiguousArray<UInt8>(repeating: 0, count: positions.count)
        if columns > 0
        {
            for rowStart in stride(from: 0, to: positions.count, by: columns)
            {
                strokeStarts[rowStart] = 1
            }
        }

        let points = try PointLayout.points(positions: positions,
                                            normal: PointLayout.normal(orientation: orientation),
                                            strokeStarts: strokeStarts,
                                            allocator: self.context.gpuAllocator,
                                            label: "Points Grid")
        self.outputPoints.send(points, force: true)
    }
}
