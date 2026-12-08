import Testing
import Foundation
import Metal
import simd
@testable import Fabric
import Satin

@Suite("Stream Sort, Stream Gather and Stream Offset", .serialized)
struct SortGatherOffsetTests
{
    /// Pulls whatever it is wired to, so the nodes before it run.
    private final class PullingConsumer: Node
    {
        override class var name: String { "Pulling Consumer" }
        override class var nodeType: Node.NodeType { .Debug }
        override class var nodeExecutionMode: Node.ExecutionMode { .Consumer }
        override class var nodeTimeMode: Node.TimeMode { .None }
        override class var nodeDescription: String { "Pulls values for tests" }
        override class func registerPorts(context: Context) -> [(name: String, port: Fabric.Port)]
        {
            super.registerPorts(context: context) + [("input", NodePort<PortValue>(name: "Value", kind: .Inlet))]
        }
        var input: NodePort<PortValue> { port(named: "input") }
    }

    private func readback(_ outlet: Fabric.Port, type: PortType, in graph: Graph, _ harness: GraphExecutionTestHarness) -> StreamToArrayNode
    {
        let readback = StreamToArrayNode(context: harness.context, strategy: type)
        readback.executionPolicy = .synchronous
        let consumer = PullingConsumer(context: harness.context)
        graph.addNode(readback)
        graph.addNode(consumer)
        graph.connect(outlet, to: readback.port(named: "inputStream"))
        graph.connect(readback.port(named: "outputArray"), to: consumer.input)
        return readback
    }

    private func values<Element: GPUStreamElement>(_ readback: StreamToArrayNode, as _: Element.Type) -> ContiguousArray<Element>?
    {
        (readback.findPort(named: "outputArray") as NodePort<ContiguousArray<Element>>?)?.value
    }

    private func runFrame(_ graph: Graph, _ harness: GraphExecutionTestHarness) throws
    {
        let renderer = harness.graphRenderer(for: graph)
        try renderer.startExecution()
        defer { try? renderer.stopExecution() }
        let commands = try #require(renderer.makeCommandBuffer())
        try renderer.execute(graph: graph, executionInfo: harness.makeExecutionInfo(frameNumber: 0),
                             renderPassDescriptor: MTLRenderPassDescriptor(), commandBuffer: commands)
        commands.commit()
        commands.waitUntilCompleted()
        #expect(commands.status == .completed)
    }

    private func stream<Element: GPUStreamElement>(_ values: ContiguousArray<Element>, _ harness: GraphExecutionTestHarness) throws -> GPUStream<Element>
    {
        try GPUStream(attribute: try Element.publishStream(values, allocator: harness.context.gpuAllocator).attribute)
    }

    /// Stream Sort's indices for `keys`, read back.
    private func sorted(_ keys: GPUStream<Float>, descending: Bool = false) throws -> ContiguousArray<Int>?
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return nil }
        let graph = Graph(context: harness.context)
        let sort = StreamSortNode(context: harness.context)
        graph.addNode(sort)
        sort.inputKeys.value = keys
        sort.inputDescending.value = descending
        let indices = readback(sort.outputIndices, type: .Int, in: graph, harness)
        // A release build may free the graph after its last use, before the readback is read.
        return try withExtendedLifetime(graph)
        {
            try runFrame(graph, harness)
            #expect(sort.deriveStatuses().isEmpty)
            return values(indices, as: Int.self)
        }
    }

    @Test("Stream Sort orders indices by key, negatives included, and keeps equal keys in order")
    func sortsByKey() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let keys = try stream(ContiguousArray<Float>([3, -1, 2, -5, 2, 0]), harness)
        #expect(try sorted(keys) == [3, 1, 5, 2, 4, 0])
        #expect(try sorted(keys, descending: true) == [0, 2, 4, 5, 1, 3], "equal keys keep their order either way")
    }

    @Test("Stream Sort sorts a large stream as the CPU does")
    func sortsManyKeys() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        var generator = SystemRandomNumberGenerator()
        let keys = ContiguousArray((0 ..< 20_000).map { _ in Float.random(in: -1000 ... 1000, using: &generator) })
        let expected = keys.indices.sorted { keys[$0] < keys[$1] || (keys[$0] == keys[$1] && $0 < $1) }
        #expect(try sorted(try stream(keys, harness)).map(Array.init) == expected)
    }

    @Test("Stream Sort puts the keys a GPU pass counted first, and carries their count")
    func sortsCountedKeysFirst() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let arguments = try #require(harness.context.device.makeBuffer(length: DrawArguments.recordLength, options: .storageModeShared))
        arguments.contents().storeBytes(of: UInt32(3), as: UInt32.self)
        let values = try Float.publishStream(ContiguousArray<Float>([5, 1, 3, -9, -8]), allocator: harness.context.gpuAllocator).attribute
        let keys = try GPUStream<Float>(attribute: values, count: .gpu(try DrawArguments(buffer: arguments, offset: 0), capacity: 5))
        // Stream to Array reads only the counted 3: the counted keys sorted, the two past it never first.
        #expect(try sorted(keys) == [1, 2, 0])
    }

    @Test("Stream Gather sorts positions by Stream Sort's indices, and an index past the end gives zero")
    func gathersByIndices() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let graph = Graph(context: harness.context)
        let gather = StreamGatherNode(context: harness.context, strategy: PortType.Vector3)
        #expect(gather.ports.map(\.name) == ["Values", "Indices", "Gathered"])
        graph.addNode(gather)
        try #require(gather.findPort(named: "inputValues") as NodePort<GPUStream<simd_float3>>?).value =
            try stream(ContiguousArray<simd_float3>([[0, 0, 0], [1, 1, 1], [2, 2, 2]]), harness)
        gather.inputIndices.value = try stream(ContiguousArray<Int>([2, 0, 0, 7, -1]), harness)
        let gathered = readback(gather.port(named: "outputStream"), type: .Vector3, in: graph, harness)
        try runFrame(graph, harness)
        #expect(values(gathered, as: simd_float3.self) == [[2, 2, 2], [0, 0, 0], [0, 0, 0], [0, 0, 0], [0, 0, 0]])
    }

    @Test("Stream Gather moves Bool and Transform elements as they are")
    func gathersAnyType() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let graph = Graph(context: harness.context)
        let flags = StreamGatherNode(context: harness.context, strategy: PortType.Bool)
        let transforms = StreamGatherNode(context: harness.context, strategy: PortType.Transform)
        for node in [flags, transforms] as [Node] { graph.addNode(node) }
        let reverse = try stream(ContiguousArray<Int>([1, 0]), harness)
        try #require(flags.findPort(named: "inputValues") as NodePort<GPUStream<Bool>>?).value = try stream(ContiguousArray([true, false]), harness)
        flags.inputIndices.value = reverse
        var moved = matrix_identity_float4x4
        moved.columns.3 = [4, 5, 6, 1]
        try #require(transforms.findPort(named: "inputValues") as NodePort<GPUStream<simd_float4x4>>?).value =
            try stream(ContiguousArray([matrix_identity_float4x4, moved]), harness)
        transforms.inputIndices.value = reverse
        let flagsBack = readback(flags.port(named: "outputStream"), type: .Bool, in: graph, harness)
        let transformsBack = readback(transforms.port(named: "outputStream"), type: .Transform, in: graph, harness)
        try runFrame(graph, harness)
        #expect(values(flagsBack, as: Bool.self) == [false, true])
        #expect(values(transformsBack, as: simd_float4x4.self) == [moved, matrix_identity_float4x4])
    }

    @Test("Points Sort orders points back to front from the camera, and Points Gather moves each point's color with it")
    func sortsPointsWithTheirAttributes() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let allocator = harness.context.gpuAllocator
        let positions = ContiguousArray<simd_float3>([[0, 0, 1], [0, 0, 3], [0, 0, 2]])
        let colors = ContiguousArray<simd_float4>([[1, 0, 0, 1], [0, 1, 0, 1], [0, 0, 1, 1]])
        let points = try Satin.Points(attributes: [
            (.position, try simd_float3.publishStream(positions, allocator: allocator).attribute),
            (.color, try simd_float4.publishStream(colors, allocator: allocator).attribute),
        ], bounds: nil)

        let graph = Graph(context: harness.context)
        let sort = PointsSortNode(context: harness.context)
        sort.inputCameraPosition.value = [0, 0, 10]
        let gather = PointsGatherNode(context: harness.context)
        for node in [sort, gather] as [Node] { graph.addNode(node) }
        sort.inputPoints.value = points
        gather.inputPoints.value = points
        graph.connect(sort.outputOrder, to: gather.inputIndices)
        let decompose = DecomposePointsNode(context: harness.context, settings: PointsSettings(
            hasNormals: false, hasColors: true, hasSizes: false, hasTexcoords: false, hasScales: false, hasRotations: false, customAttributes: []))
        graph.addNode(decompose)
        graph.connect(gather.outputPoints, to: decompose.inputPoints)
        let sortedPositions = readback(decompose.outputPositions, type: .Vector3, in: graph, harness)
        let sortedColors = readback(decompose.port(named: "outputColors"), type: .Vector4, in: graph, harness)
        let order = readback(sort.outputOrder, type: .Int, in: graph, harness)
        try runFrame(graph, harness)

        // Farthest from z = 10 first: z = 1, then 2, then 3, each with its own color.
        #expect(values(order, as: Int.self) == [0, 2, 1])
        #expect(values(sortedPositions, as: simd_float3.self) == [[0, 0, 1], [0, 0, 2], [0, 0, 3]])
        #expect(values(sortedColors, as: simd_float4.self) == [[1, 0, 0, 1], [0, 0, 1, 1], [0, 1, 0, 1]])
        #expect(sort.deriveStatuses().isEmpty)
    }

    @Test("Stream Interleave takes A and B in turn, twice their count, and doubles a GPU-written count")
    func interleaves() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let graph = Graph(context: harness.context)
        let interleave = StreamInterleaveNode(context: harness.context, strategy: PortType.Vector3)
        #expect(interleave.ports.map(\.name) == ["A", "B", "Interleaved"])
        graph.addNode(interleave)
        try #require(interleave.findPort(named: "inputA") as NodePort<GPUStream<simd_float3>>?).value =
            try stream(ContiguousArray<simd_float3>([[0, 0, 0], [1, 0, 0]]), harness)
        try #require(interleave.findPort(named: "inputB") as NodePort<GPUStream<simd_float3>>?).value =
            try stream(ContiguousArray<simd_float3>([[0, 1, 0], [1, 1, 0]]), harness)
        let lines = readback(interleave.port(named: "outputStream"), type: .Vector3, in: graph, harness)
        try runFrame(graph, harness)
        #expect(values(lines, as: simd_float3.self) == [[0, 0, 0], [0, 1, 0], [1, 0, 0], [1, 1, 0]])
        #expect(interleave.deriveStatuses().isEmpty)

        // A GPU count of one pair of three draws two elements.
        let counted = Graph(context: harness.context)
        let pairs = StreamInterleaveNode(context: harness.context, strategy: PortType.Float)
        counted.addNode(pairs)
        let arguments = try #require(harness.context.device.makeBuffer(length: DrawArguments.recordLength, options: .storageModeShared))
        arguments.contents().storeBytes(of: UInt32(1), as: UInt32.self)
        let count = GPUStreamCount.gpu(try DrawArguments(buffer: arguments, offset: 0), capacity: 3)
        let a = try Float.publishStream(ContiguousArray<Float>([1, 2, 3]), allocator: harness.context.gpuAllocator).attribute
        let b = try Float.publishStream(ContiguousArray<Float>([4, 5, 6]), allocator: harness.context.gpuAllocator).attribute
        try #require(pairs.findPort(named: "inputA") as NodePort<GPUStream<Float>>?).value = try GPUStream(attribute: a, count: count)
        try #require(pairs.findPort(named: "inputB") as NodePort<GPUStream<Float>>?).value = try GPUStream(attribute: b, count: count)
        let countedBack = readback(pairs.port(named: "outputStream"), type: .Float, in: counted, harness)
        try runFrame(counted, harness)
        #expect(values(countedBack, as: Float.self) == [1, 4])
    }

    @Test("Stream Interleave repeats the shorter stream's last element, with a warning")
    func interleaveShorterRepeatsLast() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let graph = Graph(context: harness.context)
        let interleave = StreamInterleaveNode(context: harness.context, strategy: PortType.Float)
        graph.addNode(interleave)
        try #require(interleave.findPort(named: "inputA") as NodePort<GPUStream<Float>>?).value = try stream(ContiguousArray<Float>([1, 2]), harness)
        try #require(interleave.findPort(named: "inputB") as NodePort<GPUStream<Float>>?).value = try stream(ContiguousArray<Float>([1, 2, 3]), harness)
        let back = readback(interleave.port(named: "outputStream"), type: .Float, in: graph, harness)
        try withExtendedLifetime(graph)
        {
            try runFrame(graph, harness)
            #expect(values(back, as: Float.self) == [1, 1, 2, 2, 2, 3])
            #expect(interleave.deriveStatuses().contains { if case .warning = $0 { return true } else { return false } })
        }
    }

    @Test("Stream Interleave pairs a one-element stream with every element of the other, wired either way")
    func interleaveOneElementApplies() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        for (a, b, expected) in [([1, 2], [9], [1, 9, 2, 9]), ([9], [1, 2], [9, 1, 9, 2])] as [([Float], [Float], [Float])]
        {
            let graph = Graph(context: harness.context)
            let interleave = StreamInterleaveNode(context: harness.context, strategy: PortType.Float)
            graph.addNode(interleave)
            try #require(interleave.findPort(named: "inputA") as NodePort<GPUStream<Float>>?).value = try stream(ContiguousArray(a), harness)
            try #require(interleave.findPort(named: "inputB") as NodePort<GPUStream<Float>>?).value = try stream(ContiguousArray(b), harness)
            let back = readback(interleave.port(named: "outputStream"), type: .Float, in: graph, harness)
            try withExtendedLifetime(graph)
            {
                try runFrame(graph, harness)
                #expect(values(back, as: Float.self) == ContiguousArray(expected))
                #expect(interleave.deriveStatuses().isEmpty)
            }
        }
    }

    @Test("Stream Deinterleave undoes Stream Interleave")
    func deinterleaveUndoesInterleave() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let graph = Graph(context: harness.context)
        let interleave = StreamInterleaveNode(context: harness.context, strategy: PortType.Vector3)
        let deinterleave = StreamDeinterleaveNode(context: harness.context, strategy: PortType.Vector3)
        #expect(deinterleave.ports.map(\.name) == ["Stream", "A", "B"])
        graph.addNode(interleave)
        graph.addNode(deinterleave)
        let starts: ContiguousArray<simd_float3> = [[0, 0, 0], [1, 0, 0], [2, 0, 0]]
        let ends: ContiguousArray<simd_float3> = [[0, 1, 0], [1, 1, 0], [2, 1, 0]]
        try #require(interleave.findPort(named: "inputA") as NodePort<GPUStream<simd_float3>>?).value = try stream(starts, harness)
        try #require(interleave.findPort(named: "inputB") as NodePort<GPUStream<simd_float3>>?).value = try stream(ends, harness)
        graph.connect(interleave.port(named: "outputStream"), to: deinterleave.port(named: "inputStream"))
        let a = readback(deinterleave.port(named: "outputA"), type: .Vector3, in: graph, harness)
        let b = readback(deinterleave.port(named: "outputB"), type: .Vector3, in: graph, harness)
        try runFrame(graph, harness)
        #expect(values(a, as: simd_float3.self) == starts)
        #expect(values(b, as: simd_float3.self) == ends)
        #expect(deinterleave.deriveStatuses().isEmpty)
    }

    @Test("Stream Deinterleave leaves out an odd last element, with a warning, and halves a GPU-written count")
    func deinterleaveOddAndGPUCount() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let graph = Graph(context: harness.context)
        let deinterleave = StreamDeinterleaveNode(context: harness.context, strategy: PortType.Float)
        graph.addNode(deinterleave)
        try #require(deinterleave.findPort(named: "inputStream") as NodePort<GPUStream<Float>>?).value =
            try stream(ContiguousArray<Float>([1, 2, 3, 4, 5]), harness)
        let a = readback(deinterleave.port(named: "outputA"), type: .Float, in: graph, harness)
        let b = readback(deinterleave.port(named: "outputB"), type: .Float, in: graph, harness)
        try runFrame(graph, harness)
        #expect(values(a, as: Float.self) == [1, 3])
        #expect(values(b, as: Float.self) == [2, 4])
        #expect(deinterleave.deriveStatuses().count == 1)

        // A GPU count of five of six gives each two elements, without a warning: the CPU can't know it.
        let counted = Graph(context: harness.context)
        let halves = StreamDeinterleaveNode(context: harness.context, strategy: PortType.Float)
        counted.addNode(halves)
        let arguments = try #require(harness.context.device.makeBuffer(length: DrawArguments.recordLength, options: .storageModeShared))
        arguments.contents().storeBytes(of: UInt32(5), as: UInt32.self)
        let count = GPUStreamCount.gpu(try DrawArguments(buffer: arguments, offset: 0), capacity: 6)
        let six = try Float.publishStream(ContiguousArray<Float>([1, 2, 3, 4, 5, 6]), allocator: harness.context.gpuAllocator).attribute
        try #require(halves.findPort(named: "inputStream") as NodePort<GPUStream<Float>>?).value = try GPUStream(attribute: six, count: count)
        let countedA = readback(halves.port(named: "outputA"), type: .Float, in: counted, harness)
        let countedB = readback(halves.port(named: "outputB"), type: .Float, in: counted, harness)
        try runFrame(counted, harness)
        #expect(values(countedA, as: Float.self) == [1, 3])
        #expect(values(countedB, as: Float.self) == [2, 4])
        #expect(halves.deriveStatuses().isEmpty)
    }

    /// Stream Split's streams of `input`, read back, with its statuses.
    private func split(_ input: ContiguousArray<Float>, mode: StreamSplitMode, streamCount: Int, blockSize: Int,
                       _ harness: GraphExecutionTestHarness) throws -> (streams: [ContiguousArray<Float>], statuses: [NodeStatus])
    {
        let graph = Graph(context: harness.context)
        let node = StreamSplitNode(context: harness.context,
                                   settings: StreamSplitSettings(strategy: PortType.Float.rawValue, mode: mode, streamCount: streamCount))
        graph.addNode(node)
        try #require(node.findPort(named: "inputStream") as NodePort<GPUStream<Float>>?).value = try stream(input, harness)
        if mode == .roundRobin
        {
            try #require(node.findPort(named: "inputBlockSize") as ParameterPort<Int>?).value = blockSize
        }
        let readbacks = (0..<streamCount).map { readback(node.port(named: StreamSplitNode.outputPortName($0)), type: .Float, in: graph, harness) }
        try runFrame(graph, harness)
        return (readbacks.map { values($0, as: Float.self) ?? [] }, node.deriveStatuses())
    }

    @Test("Stream Split Round Robin deals Block Size elements to each stream in turn")
    func splitRoundRobin() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let twelve = ContiguousArray<Float>((0..<12).map(Float.init))

        let ones = try split(twelve, mode: .roundRobin, streamCount: 3, blockSize: 1, harness)
        #expect(ones.streams == [[0, 3, 6, 9], [1, 4, 7, 10], [2, 5, 8, 11]])
        #expect(ones.statuses.isEmpty)

        let twos = try split(twelve, mode: .roundRobin, streamCount: 3, blockSize: 2, harness)
        #expect(twos.streams == [[0, 1, 6, 7], [2, 3, 8, 9], [4, 5, 10, 11]])
        #expect(twos.statuses.isEmpty)

        // Rounds of 2 × 4 = 8: one whole round, the last 4 left out with a warning.
        let partial = try split(twelve, mode: .roundRobin, streamCount: 2, blockSize: 4, harness)
        #expect(partial.streams == [[0, 1, 2, 3], [4, 5, 6, 7]])
        #expect(partial.statuses.count == 1)
    }

    @Test("Stream Split Planar cuts the stream into one equal block per stream")
    func splitPlanar() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let planar = try split(ContiguousArray<Float>((0..<12).map(Float.init)), mode: .planar, streamCount: 3, blockSize: 0, harness)
        #expect(planar.streams == [[0, 1, 2, 3], [4, 5, 6, 7], [8, 9, 10, 11]])
        #expect(planar.statuses.isEmpty)

        let uneven = try split(ContiguousArray<Float>((0..<7).map(Float.init)), mode: .planar, streamCount: 2, blockSize: 0, harness)
        #expect(uneven.streams == [[0, 1, 2], [3, 4, 5]])
        #expect(uneven.statuses.count == 1)
    }

    @Test("Stream Split's settings set its outputs and Block Size, keeping the outputs that remain")
    func splitPorts() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let node = StreamSplitNode(context: harness.context, strategy: PortType.Float)
        #expect(node.ports.map(\.name) == ["Stream", "Block Size", "Stream 1", "Stream 2"])
        let first: Fabric.Port = node.port(named: StreamSplitNode.outputPortName(0))

        node.setStreamCount(4)
        #expect(node.ports.map(\.name) == ["Stream", "Block Size", "Stream 1", "Stream 2", "Stream 3", "Stream 4"])
        #expect((node.port(named: StreamSplitNode.outputPortName(0)) as Fabric.Port) === first)

        node.setMode(.planar)
        #expect(node.ports.map(\.name) == ["Stream", "Stream 1", "Stream 2", "Stream 3", "Stream 4"])

        node.setStreamCount(99)
        #expect(node.streamCount == streamSplitMaximumStreamCount)
    }

    @Test("Stream Distance Matrix measures every unique pair once, in upper-triangle order, with their indices")
    func distanceMatrix() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let graph = Graph(context: harness.context)
        let matrix = StreamDistanceMatrixNode(context: harness.context, strategy: PortType.Vector3)
        #expect(matrix.ports.map(\.name) == ["Stream", "Distance Metric", "Distances", "First", "Second"])
        graph.addNode(matrix)
        let points: ContiguousArray<simd_float3> = [[0, 0, 0], [3, 0, 0], [3, 4, 0], [0, 4, 0]]
        try #require(matrix.findPort(named: "inputStream") as NodePort<GPUStream<simd_float3>>?).value = try stream(points, harness)
        let distances = readback(matrix.outputDistances, type: .Float, in: graph, harness)
        let first = readback(matrix.outputFirst, type: .Int, in: graph, harness)
        let second = readback(matrix.outputSecond, type: .Int, in: graph, harness)
        try runFrame(graph, harness)

        // (0,1) (0,2) (0,3) (1,2) (1,3) (2,3): a 3 × 4 rectangle's sides and diagonals.
        #expect(values(first, as: Int.self) == [0, 0, 0, 1, 1, 2])
        #expect(values(second, as: Int.self) == [1, 2, 3, 2, 3, 3])
        let measured = try #require(values(distances, as: Float.self))
        #expect(measured.count == 6)
        #expect(zip(measured, [Float(3), 5, 4, 4, 5, 3]).allSatisfy { abs($0 - $1) < 1e-4 })
        #expect(matrix.deriveStatuses().isEmpty)
    }

    @Test("Stream Distance Matrix past Maximum Pairs measures the first elements it allows, with a warning")
    func distanceMatrixClamps() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let graph = Graph(context: harness.context)
        let matrix = StreamDistanceMatrixNode(context: harness.context,
                                              settings: StreamDistanceMatrixSettings(strategy: PortType.Float.rawValue, maximumPairs: 5))
        graph.addNode(matrix)
        try #require(matrix.findPort(named: "inputStream") as NodePort<GPUStream<Float>>?).value = try stream(ContiguousArray<Float>([1, 2, 4, 8]), harness)
        let distances = readback(matrix.outputDistances, type: .Float, in: graph, harness)
        try runFrame(graph, harness)

        // 4 elements make 6 pairs, more than 5: the first 3 make 3.
        #expect(values(distances, as: Float.self) == [1, 3, 2])
        #expect(matrix.deriveStatuses().count == 1)
        #expect(matrix.deriveStatuses().first.map { if case .warning = $0 { true } else { false } } == true)
    }

    @Test("Stream Distance Matrix's element count is the most whose pairs fit")
    func distanceMatrixElementCount()
    {
        #expect(StreamDistanceMatrixNode.elementCount(withinPairs: 0) == 1)
        #expect(StreamDistanceMatrixNode.elementCount(withinPairs: 5) == 3)
        #expect(StreamDistanceMatrixNode.elementCount(withinPairs: 6) == 4)
        #expect(StreamDistanceMatrixNode.elementCount(withinPairs: 4_000_000) == 2828)
    }

    @Test("Stream Offset wraps or clamps, and with Pairwise Distance gives each point's distance to the next")
    func offsetsAndConsecutiveDistances() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16) else { return }
        let graph = Graph(context: harness.context)
        let positions = try stream(ContiguousArray<simd_float3>([[0, 0, 0], [3, 0, 0], [3, 4, 0]]), harness)
        let wrap = StreamOffsetNode(context: harness.context, strategy: PortType.Vector3)
        let clamp = StreamOffsetNode(context: harness.context, strategy: PortType.Vector3)
        clamp.inputEnds.value = StreamOffsetNode.clamp
        let distances = StreamPairwiseDistanceNode(context: harness.context, strategy: PortType.Vector3)
        for node in [wrap, clamp, distances] as [Node] { graph.addNode(node) }
        for node in [wrap, clamp] as [Node]
        {
            try #require(node.findPort(named: "inputStream") as NodePort<GPUStream<simd_float3>>?).value = positions
        }
        try #require(distances.findPort(named: "inputA") as NodePort<GPUStream<simd_float3>>?).value = positions
        graph.connect(wrap.port(named: "outputStream"), to: distances.port(named: "inputB"))

        let clamped = readback(clamp.port(named: "outputStream"), type: .Vector3, in: graph, harness)
        let lengths = readback(distances.outputDistances, type: .Float, in: graph, harness)
        try runFrame(graph, harness)
        #expect(values(clamped, as: simd_float3.self) == [[3, 0, 0], [3, 4, 0], [3, 4, 0]])
        #expect(values(lengths, as: Float.self) == [3, 4, 5], "0→1, 1→2, and 2 back round to 0")
    }
}
