#if os(macOS)
import Testing
import Foundation
import AppKit
import Metal
import simd
@testable import Fabric
import Satin

/// The Cursor node places events where the renderer says they fall in the output view, so it is
/// right wherever the view is hosted, filling a window or behind the editor's node canvas.
@Suite("Cursor", .serialized)
struct CursorNodeTests
{
    private func press(at location: simd_float2?, viewSize: simd_float2? = nil, harness: GraphExecutionTestHarness, node: CursorNode) throws
    {
        // Far from `location` in the window, as behind the node canvas, where the view doesn't fill it.
        let event = try #require(NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 900, y: 700), modifierFlags: [],
                                                    timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0,
                                                    clickCount: 1, pressure: 1))
        let info = GraphExecutionInfo(timing: harness.makeExecutionInfo().timing, iterationInfo: nil,
                                      eventInfo: GraphEventInfo(event: event, location: location, viewSize: viewSize))
        let commandBuffer = try #require(harness.context.device.makeCommandQueue()?.makeCommandBuffer())
        try node.execute(renderer: harness.renderer, executionInfo: info,
                         renderPassDescriptor: MTLRenderPassDescriptor(), commandBuffer: commandBuffer)
    }

    @Test("A press reports where it falls in the output view, in Pixels and Units, and Tap")
    func pressInOutputView() throws
    {
        let harness = try #require(GraphExecutionTestHarness(renderWidth: 320, renderHeight: 180))
        let node = CursorNode(context: harness.context)
        try press(at: [40, 30], harness: harness, node: node)

        #expect(node.outputTap.value == true)
        #expect(node.outputCursorPosition.value == simd_float2(40, 30), "the view's location, not the window's")
        let units = CursorNode.fabricUnitPosition(from: [40, 30], renderSize: (width: 320, height: 180))
        #expect(node.outputCursorPositionInFabricUnits.value == units)
        #expect(abs(units.x - -0.75) < 1e-5)
    }

    @Test("Units span -1...1 across and -aspect...aspect up the view when the render size isn't the view's")
    func unitsSpanTheViewAtAnotherRenderSize() throws
    {
        // Rendered at twice the view's size, as at a fixed resolution or a backing scale the view doesn't report.
        let harness = try #require(GraphExecutionTestHarness(renderWidth: 640, renderHeight: 360))
        let node = CursorNode(context: harness.context)
        let aspect: Float = 360.0 / 640.0

        try press(at: [0, 0], viewSize: [320, 180], harness: harness, node: node)
        let bottomLeft = try #require(node.outputCursorPositionInFabricUnits.value)
        #expect(abs(bottomLeft.x - -1) < 1e-5 && abs(bottomLeft.y - -aspect) < 1e-5)

        try press(at: [320, 180], viewSize: [320, 180], harness: harness, node: node)
        let topRight = try #require(node.outputCursorPositionInFabricUnits.value)
        #expect(abs(topRight.x - 1) < 1e-5 && abs(topRight.y - aspect) < 1e-5)
        #expect(node.outputCursorPosition.value == simd_float2(640, 360), "Pixels are the render's")

        try press(at: [160, 90], viewSize: [320, 180], harness: harness, node: node)
        #expect(node.outputCursorPositionInFabricUnits.value == simd_float2(0, 0))
    }

    @Test("Without a placed location the window's is used, as before")
    func pressWithoutLocation() throws
    {
        let harness = try #require(GraphExecutionTestHarness(renderWidth: 320, renderHeight: 180))
        let node = CursorNode(context: harness.context)
        try press(at: nil, harness: harness, node: node)
        #expect(node.outputCursorPosition.value == simd_float2(900, 700))
    }
}
#endif
