import Testing
import Foundation
import Metal
import simd
@testable import Fabric
import Satin

/// Geometry outlets send without `force`: a port sends the same geometry again exactly when its
/// content revision moved since the port last held it.
@Suite("Geometry sends by content revision", .serialized)
struct GeometryContentRevisionPortTests
{
    @Test("The same geometry is sent again only once its content changed")
    func sameGeometrySendsOnlyWhenChanged() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let geometry = Geometry(context: harness.context,
                                points: try Points(positions: [[0, 0, 0], [1, 1, 1]], allocator: harness.context.gpuAllocator),
                                primitiveType: .point)
        let outlet = NodePort<Geometry>(name: "Geometry", kind: .Outlet)
        outlet.send(geometry)
        #expect(outlet.valueDidChange)

        outlet.valueDidChange = false
        outlet.send(geometry)
        #expect(!outlet.valueDidChange, "Unchanged: nothing is sent")

        geometry.suppliedBounds = Bounds(min: .zero, max: .one)
        outlet.send(geometry)
        #expect(outlet.valueDidChange, "Changed in place: sent again")
    }

    @Test("A boxed geometry on a virtual port is sent again once its content changed")
    func boxedGeometrySendsWhenChanged() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let geometry = Geometry(context: harness.context,
                                points: try Points(positions: [[0, 0, 0], [1, 1, 1]], allocator: harness.context.gpuAllocator),
                                primitiveType: .point)
        let outlet = NodePort<PortValue>(name: "Value", kind: .Outlet)
        outlet.send(.Geometry(geometry))
        outlet.valueDidChange = false
        outlet.send(.Geometry(geometry))
        #expect(!outlet.valueDidChange)

        geometry.primitiveType = .line
        outlet.send(.Geometry(geometry))
        #expect(outlet.valueDidChange)
    }

    @Test("A shape's parameter change reaches its outlet though the shape builds lazily; no change sends nothing")
    func lazyShapeSendsOnParameterChange() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let box = BoxGeometryNode(context: harness.context)
        try harness.execute(box)
        #expect(box.outputGeometry.value != nil)

        box.outputGeometry.valueDidChange = false
        try harness.execute(box)
        #expect(!box.outputGeometry.valueDidChange, "Nothing changed: nothing is sent")

        box.inputWidthParam.value = 3
        try harness.execute(box)
        #expect(box.outputGeometry.valueDidChange)
        let bounds = try #require(box.outputGeometry.value?.bounds)
        #expect(abs(bounds.max.x - bounds.min.x - 3) < 1e-4)
    }
}
