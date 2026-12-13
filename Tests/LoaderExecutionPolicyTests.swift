//
//  LoaderExecutionPolicyTests.swift
//  Fabric
//

import XCTest
import Metal
import Satin
@testable import Fabric

/// Both loaders' Execution Policy, run through a graph as the editor and exports do.
final class LoaderExecutionPolicyTests: XCTestCase
{
    /// A graph holding one node, evaluated a frame at a time.
    private final class Harness
    {
        let context: Context
        let graph: Graph
        let renderer: GraphRenderer
        private var frame = 0

        init() throws
        {
            guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("No Metal device") }
            context = Context(device: device, sampleCount: 1, colorPixelFormat: .bgra8Unorm, depthPixelFormat: .depth32Float)
            graph = Graph(context: context)
            renderer = GraphRenderer(context: context, graph: graph)
        }

        func start(_ node: Node) throws
        {
            graph.addNode(node)
            // Nothing is wired to the node, and the renderer only starts nodes something uses.
            node.outputPorts().forEach { $0.published = true }
            try renderer.startExecution()
        }

        func runFrame() throws
        {
            let time = TimeInterval(frame)
            let info = GraphExecutionInfo(timing: GraphExecutionTiming(time: time, deltaTime: 0, displayTime: time, systemTime: time,
                                                                       hostMediaTime: time, frameNumber: frame))
            frame += 1
            let commands = try XCTUnwrap(renderer.makeCommandBuffer())
            try renderer.execute(graph: graph, executionInfo: info, renderPassDescriptor: MTLRenderPassDescriptor(), commandBuffer: commands,
                                 // Nothing here draws what the loader outputs, so nothing else would pull on it.
                                 forceEvaluationForTheseNodes: graph.nodes)
            commands.commit()
            commands.waitUntilCompleted()
        }

        /// Runs frames until `done`, up to 5 s.
        func runFrames(until done: () -> Bool) throws
        {
            let deadline = Date().addingTimeInterval(5)
            while !done() && Date() < deadline
            {
                try runFrame()
                Thread.sleep(forTimeInterval: 0.005)
            }
        }
    }

    private func temporaryFile(_ name: String, _ contents: Data) throws -> URL
    {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent(name)
        try contents.write(to: url)
        return url
    }

    private func cloud(_ points: Int) throws -> URL
    {
        try temporaryFile("cloud.xyz", Data((0 ..< points).map { "\($0) 0 0\n" }.joined().utf8))
    }

    /// One 32-byte .splat record: position, scale, rgba, rotation.
    private func splat() throws -> URL
    {
        var data = Data()
        for value: Float in [0, 0, 0, 0.1, 0.1, 0.1] { withUnsafeBytes(of: value) { data.append(contentsOf: $0) } }
        data.append(contentsOf: [255, 128, 0, 255, 255, 128, 128, 128])
        return try temporaryFile("one.splat", data)
    }

    // MARK: - Point Loader

    func testLoadersStartSynchronous() throws
    {
        let harness = try Harness()
        XCTAssertEqual(PointLoaderNode(context: harness.context).executionPolicy, .synchronous)
        XCTAssertEqual(GaussianSplatLoaderNode(context: harness.context).executionPolicy, .synchronous)
    }

    func testSynchronousPointsArriveInTheSameFrame() throws
    {
        let harness = try Harness()
        let node = try PointLoaderNode(context: harness.context, fileURL: cloud(3))
        try harness.start(node)
        try harness.runFrame()

        XCTAssertEqual(node.outputPoints.value?.count, 3)
        XCTAssertEqual(node.outputCount.value, 3)
    }

    func testAsynchronousPointsArriveInALaterFrame() throws
    {
        let harness = try Harness()
        // Large enough that it can't finish within the frame that starts it.
        let node = try PointLoaderNode(context: harness.context, fileURL: cloud(300_000))
        node.executionPolicy = .asynchronous
        try harness.start(node)
        try harness.runFrame()
        XCTAssertNil(node.outputPoints.value)

        try harness.runFrames { node.outputPoints.value != nil }
        XCTAssertEqual(node.outputPoints.value?.count, 300_000)
    }

    func testSwitchingToSynchronousFinishesALoadInFlight() throws
    {
        let harness = try Harness()
        let node = try PointLoaderNode(context: harness.context, fileURL: cloud(300_000))
        node.executionPolicy = .asynchronous
        try harness.start(node)
        try harness.runFrame()
        node.executionPolicy = .synchronous
        try harness.runFrame()

        XCTAssertEqual(node.outputPoints.value?.count, 300_000)
    }

    func testSwitchingPolicyKeepsALoadedCloud() throws
    {
        let harness = try Harness()
        let node = try PointLoaderNode(context: harness.context, fileURL: cloud(3))
        try harness.start(node)
        try harness.runFrame()
        let loaded = try XCTUnwrap(node.outputPoints.value?.attribute(.position))
        node.executionPolicy = .asynchronous
        try harness.runFrame()
        node.executionPolicy = .synchronous
        try harness.runFrame()

        XCTAssertTrue(node.outputPoints.value?.attribute(.position) === loaded, "the file was read again")
    }

    // MARK: - Gaussian Splat Loader

    func testSynchronousSplatsArriveInTheSameFrame() throws
    {
        let harness = try Harness()
        let node = try GaussianSplatLoaderNode(context: harness.context, fileURL: splat())
        try harness.start(node)
        try harness.runFrame()

        XCTAssertEqual(node.outputPoints.value?.count, 1)
        XCTAssertEqual(node.outputCount.value, 1)
    }

    /// At a Time past the first GOP, so the one showing isn't the one a load starts with.
    func testSynchronous4DSceneShowsTimeInTheSameFrame() throws
    {
        let harness = try Harness()
        let node = try GaussianSplatLoaderNode(context: harness.context, fileURL: Splat4DTimelineTests.sample())
        node.inputTime.value = 1.6
        try harness.start(node)
        try harness.runFrame()

        XCTAssertEqual(node.outputPoints.value?.count, 333_824)
        XCTAssertEqual(node.outputDuration.value, 2)
    }

    // MARK: - 4D segments

    private final class Segment: SplatSegment
    {
        let index: Int
        let byteSize = 1
        init(_ index: Int) { self.index = index }
    }

    func testWaitingSegmentIsReturnedAtOnce() throws
    {
        let cache = SplatSegmentCache<Segment>(budget: 10) { Segment($0) }
        XCTAssertEqual(try cache.segment(2, policy: .synchronous)?.index, 2)
        XCTAssertTrue(cache.isResident(2))
    }

    func testWaitingJoinsAPrefetchInFlight() throws
    {
        let loads = Counter()
        let cache = SplatSegmentCache<Segment>(budget: 10) { index in
            loads.increment()
            Thread.sleep(forTimeInterval: 0.1)
            return Segment(index)
        }
        cache.prefetch(1)
        XCTAssertEqual(try cache.segment(1, policy: .synchronous)?.index, 1)
        XCTAssertEqual(loads.value, 1)
    }

    func testWaitingReportsAFailedSegment()
    {
        struct Failure: Error {}
        let cache = SplatSegmentCache<Segment>(budget: 10) { _ in throw Failure() }
        XCTAssertThrowsError(try cache.segment(0, policy: .synchronous)) { XCTAssertTrue($0 is Failure) }
    }

    func testAsynchronousSegmentDoesNotWait() throws
    {
        let gate = DispatchSemaphore(value: 0)
        let cache = SplatSegmentCache<Segment>(budget: 10) { index in gate.wait(); return Segment(index) }
        XCTAssertNil(try cache.segment(0, policy: .asynchronous))
        gate.signal()
    }

    private final class Counter: @unchecked Sendable
    {
        private let lock = NSLock()
        private var count = 0
        var value: Int { lock.withLock { count } }
        func increment() { lock.withLock { count += 1 } }
    }
}
