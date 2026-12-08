import Testing
import Foundation
import Metal
@testable import Fabric
import Satin

@Suite("Count inputs held to the device's buffer limit", .serialized)
struct StreamElementCountTests
{
    @Test("The most elements is one buffer's worth over the stride, never past Int32")
    func maximumFollowsTheDevice() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let device = harness.context.device

        #expect(StreamElementCount.maximum(stride: device.maxBufferLength, device: device) == 1)
        #expect(StreamElementCount.maximum(stride: device.maxBufferLength / 4, device: device) == 4)
        #expect(StreamElementCount.maximum(stride: 1, device: device) == min(Int(Int32.max), device.maxBufferLength))
    }

    @Test("A count past the limit is held to it with a warning, which clears once the count fits")
    func countPastTheLimitWarns() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let device = harness.context.device
        let node = RepeatNode(context: harness.context)
        // Two elements of this stride fill one buffer; nothing is allocated.
        let stride = device.maxBufferLength / 2
        var elementCount = StreamElementCount()

        #expect(elementCount.capped(5, stride: stride, device: device, node: node) == 2)
        #expect(elementCount.status == .warning("Making 2 of 5 elements, the most one buffer on this device holds"))

        #expect(elementCount.capped(2, stride: stride, device: device, node: node) == 2)
        #expect(elementCount.status == nil)

        #expect(elementCount.capped(-3, stride: stride, device: device, node: node) == 0)
        #expect(elementCount.status == nil)
    }

    @Test("A grid past the limit gives up Rows first, then Columns when one row is too many")
    func gridGivesUpRowsFirst() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let device = harness.context.device
        let node = GridPointsNode(context: harness.context)
        // Twelve elements of this stride fill one buffer; nothing is allocated.
        let stride = device.maxBufferLength / 12
        var elementCount = StreamElementCount()

        let rowsGiven = elementCount.cappedGrid(columns: 4, rows: 10, stride: stride, device: device, node: node)
        #expect(rowsGiven.columns == 4 && rowsGiven.rows == 3)
        #expect(elementCount.status == .warning("Making 4 × 3 of 4 × 10, the most one buffer on this device holds"))

        let columnsGiven = elementCount.cappedGrid(columns: 20, rows: 2, stride: stride, device: device, node: node)
        #expect(columnsGiven.columns == 12 && columnsGiven.rows == 1)

        let fits = elementCount.cappedGrid(columns: 3, rows: 4, stride: stride, device: device, node: node)
        #expect(fits.columns == 3 && fits.rows == 4)
        #expect(elementCount.status == nil)
    }

    @Test("A saved count past every device opens unchanged, so the file keeps it")
    func savedCountIsKept() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let node = RepeatNode(context: harness.context)
        node.inputCount.value = StreamElementCount.fieldMaximum

        let graph = Graph(context: harness.context)
        graph.addNode(node)
        let decoder = JSONDecoder()
        decoder.context = DecoderContext(documentContext: harness.context)
        let reopened = try decoder.decode(Graph.self, from: JSONEncoder().encode(graph)).node(forID: node.id) as? RepeatNode

        #expect(reopened?.inputCount.value == StreamElementCount.fieldMaximum)
    }
}
