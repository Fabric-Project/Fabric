import Testing
import Metal
import simd
@testable import Fabric
import Satin

@Suite("Particle Trail", .serialized)
struct ParticleTrailTests {
    @Test func registered() {
        #expect(FabricCoreNodesPlugin.additionalNodeClasses().contains { $0.name == "Particle Trail" })
    }

    private func points(_ keys: [Int], _ positions: [Float], _ harness: GraphExecutionTestHarness, liveCount: Int? = nil,
                        color: simd_float4 = [1,1,1,1], size: Float = 1) throws -> Satin.Points {
        let allocator = harness.context.gpuAllocator
        let positions = try simd_float3.publishStream(ContiguousArray(positions.map { simd_float3($0,0,0) }), allocator: allocator).attribute
        let ids = try Int.publishStream(ContiguousArray(keys), allocator: allocator).attribute
        let colors = try simd_float4.publishStream(ContiguousArray(repeating: color, count: keys.count), allocator: allocator).attribute
        let sizes = try Float.publishStream(ContiguousArray(repeating: size, count: keys.count), allocator: allocator).attribute
        var arguments: PointsDrawArguments?
        if let liveCount {
            var values: [UInt32] = [UInt32(liveCount),1,0,0]
            let buffer = try #require(harness.context.device.makeBuffer(bytes: &values, length: 16, options: .storageModeShared))
            arguments = try PointsDrawArguments(buffer: buffer, offset: 0)
        }
        return try Satin.Points(attributes: [(.position,positions),(.custom("ID"),ids),(.color,colors),(.size,sizes)],
                                topology: .implicit, bounds: .unknown, drawArguments: arguments)
    }
    private func node(_ harness: GraphExecutionTestHarness, samples: Int = 4, particles: Int = 4,
                      missing: ParticleTrailSettings.MissingParticles = .fadeOut) throws -> ParticleTrailNode {
        let node = ParticleTrailNode(context: harness.context, settings: .init(idAttribute: "ID", maximumSamples: samples, maximumParticles: particles, missingParticles: missing))
        node.inputLifetime.value = 10
        try node.enableExecution(renderer: harness.renderer)
        #expect(node.deriveStatuses().isEmpty)
        return node
    }
    private struct Snapshot {
        let attributes: [AttributeName: MTLBuffer]
        let strips: MTLBuffer
        let count: MTLBuffer
        let stripCount: Int
        var liveCount: Int { Int(count.contents().load(as: UInt32.self)) }
        func floats(_ key: AttributeName, stride: Int = 4) -> [Float] {
            guard let buffer = attributes[key] else { return [] }
            return (0..<liveCount).map { buffer.contents().advanced(by: $0 * stride).load(as: Float.self) }
        }
        var ids: [Int] {
            guard let buffer = attributes[.custom("ID")] else { return [] }
            return (0..<liveCount).map { Int(buffer.contents().advanced(by: $0 * 4).load(as: Int32.self)) }
        }
        var ranges: [Range<Int>] {
            (0..<stripCount).compactMap {
                let record = strips.contents().advanced(by: $0 * 16).load(as: SIMD4<UInt32>.self)
                return record.y == 0 ? nil : Int(record.x)..<Int(record.x + record.y)
            }
        }
        var trails: [Int: [Float]] {
            let positions = floats(.position, stride: 16)
            let keys = ids
            return Dictionary(uniqueKeysWithValues: ranges.map { (keys[$0.lowerBound], Array(positions[$0])) })
        }
    }
    private func snapshot(_ points: Satin.Points, _ commands: MTLCommandBuffer, _ harness: GraphExecutionTestHarness) throws -> Snapshot {
        guard case let .gpuStrips(topology) = points.topology else { throw TestError.missingStrips }
        let encoder = try #require(commands.makeBlitCommandEncoder())
        defer { encoder.endEncoding() }
        func copy(_ source: MTLBuffer, offset: Int = 0, length: Int? = nil) throws -> MTLBuffer {
            let length = length ?? source.length
            let target = try #require(harness.context.device.makeBuffer(length: length, options: .storageModeShared))
            encoder.copy(from: source, sourceOffset: offset, to: target, destinationOffset: 0, size: length)
            return target
        }
        var attributes: [AttributeName: MTLBuffer] = [:]
        for (key, attribute) in points.attributes { attributes[key] = try copy(attribute.buffer) }
        let arguments = try #require(points.drawArguments)
        return try Snapshot(attributes: attributes, strips: copy(topology.records), count: copy(arguments.buffer, offset: arguments.offset, length: 16), stripCount: topology.count)
    }
    private enum TestError: Error { case missingStrips }
    private func run(_ node: ParticleTrailNode, time: Int, _ harness: GraphExecutionTestHarness) throws -> Snapshot {
        let commands = try #require(harness.renderer.makeCommandBuffer())
        try node.execute(renderer: harness.renderer, executionInfo: harness.makeExecutionInfo(frameNumber: time), renderPassDescriptor: MTLRenderPassDescriptor(), commandBuffer: commands)
        let result = try snapshot(#require(node.outputPoints.value), commands, harness)
        commands.commit(); commands.waitUntilCompleted()
        #expect(commands.status == .completed)
        node.markClean()
        return result
    }

    @Test func tracksIdentityAcrossReorderingAndCapturesAttributes() throws {
        let harness = try #require(GraphExecutionTestHarness())
        let trail = try node(harness)
        trail.inputPoints.value = try points([10,20], [0,10], harness, color: [0.2,0.3,0.4,1], size: 2)
        #expect(try run(trail, time: 0, harness).liveCount == 2)
        trail.inputPoints.value = try points([20,10], [11,1], harness, size: 3)
        let result = try run(trail, time: 1, harness)
        #expect(result.trails == [10:[0,1],20:[10,11]])
        #expect(result.floats(.size).sorted() == [2,2,3,3])
        #expect(result.floats(.color, stride: 16).sorted() == [0.2,0.2,1,1])
        #expect(result.floats(.custom("Trail Age")).sorted() == [0,0,1,1])
        #expect(result.floats(.custom("Trail Progress")).sorted() == [0,0,1,1])
    }

    @Test func obeysLiveCountsAndDuplicateIDs() throws {
        let harness = try #require(GraphExecutionTestHarness())
        let trail = try node(harness)
        trail.inputPoints.value = try points([7,7,9], [1,2,99], harness, liveCount: 2)
        #expect(try run(trail, time: 0, harness).trails == [7:[1]])
        trail.inputPoints.value = try points([7,9], [3,99], harness, liveCount: 1)
        #expect(try run(trail, time: 1, harness).trails == [7:[1,3]])
    }

    @Test func boundsSamplesAndParticleCapacity() throws {
        let harness = try #require(GraphExecutionTestHarness())
        let trail = try node(harness, samples: 2, particles: 1)
        for time in 0..<4 {
            trail.inputPoints.value = try points([1], [Float(time)], harness)
            let result = try run(trail, time: time, harness)
            #expect(result.trails[1] == Array((max(0,time-1)...time).map(Float.init)))
        }
        trail.inputPoints.value = try points([1,2], [4,20], harness)
        #expect(try run(trail, time: 4, harness).trails == [1:[3,4]])
    }

    @Test func recordGatesInsertionButNotExpiry() throws {
        let harness = try #require(GraphExecutionTestHarness())
        let trail = try node(harness)
        trail.inputLifetime.value = 2
        trail.inputPoints.value = try points([1], [0], harness)
        _ = try run(trail, time: 0, harness)
        trail.inputRecord.value = false
        trail.inputPoints.value = try points([1], [10], harness)
        #expect(try run(trail, time: 1, harness).trails == [1:[0]])
        #expect(try run(trail, time: 2, harness).liveCount == 0)
        trail.inputRecord.value = true
        #expect(try run(trail, time: 3, harness).trails == [1:[10]])
    }

    @Test(arguments: [ParticleTrailSettings.MissingParticles.fadeOut, .remove])
    func disappearance(_ missing: ParticleTrailSettings.MissingParticles) throws {
        let harness = try #require(GraphExecutionTestHarness())
        let trail = try node(harness, missing: missing)
        trail.inputLifetime.value = 2
        trail.inputPoints.value = try points([1], [0], harness)
        _ = try run(trail, time: 0, harness)
        trail.inputPoints.value = nil
        #expect(try run(trail, time: 1, harness).liveCount == (missing == .remove ? 0 : 1))
        #expect(try run(trail, time: 2, harness).liveCount == 0)
    }

    @Test func minimumDistanceResetAndRewind() throws {
        let harness = try #require(GraphExecutionTestHarness())
        let trail = try node(harness)
        trail.inputMinimumDistance.value = 2
        trail.inputPoints.value = try points([1], [0], harness)
        _ = try run(trail, time: 0, harness)
        trail.inputPoints.value = try points([1], [1], harness)
        #expect(try run(trail, time: 1, harness).trails == [1:[0]])
        trail.inputPoints.value = try points([1], [3], harness)
        #expect(try run(trail, time: 2, harness).trails == [1:[0,3]])
        trail.inputReset.value = true
        #expect(try run(trail, time: 3, harness).trails == [1:[3]])
        trail.inputPoints.value = try points([1], [6], harness)
        #expect(try run(trail, time: 4, harness).trails == [1:[3,6]])
        #expect(try run(trail, time: 1, harness).trails == [1:[6]])
    }

    @Test func publicationsSurviveLaterEvaluationsOnSameCommandBuffer() throws {
        let harness = try #require(GraphExecutionTestHarness())
        let trail = try node(harness)
        let commands = try #require(harness.renderer.makeCommandBuffer())
        trail.inputPoints.value = try points([1], [0], harness)
        try trail.execute(renderer: harness.renderer, executionInfo: harness.makeExecutionInfo(), renderPassDescriptor: MTLRenderPassDescriptor(), commandBuffer: commands)
        let first = try #require(trail.outputPoints.value)
        trail.inputPoints.value = try points([1], [1], harness)
        try trail.execute(renderer: harness.renderer, executionInfo: harness.makeExecutionInfo(), renderPassDescriptor: MTLRenderPassDescriptor(), commandBuffer: commands)
        let second = try #require(trail.outputPoints.value)
        // Copy BOTH after the second evaluation, to catch history/output aliasing.
        let before = try snapshot(first, commands, harness)
        let after = try snapshot(second, commands, harness)
        commands.commit(); commands.waitUntilCompleted()
        #expect(commands.status == .completed)
        #expect(before.trails == [1:[0]])
        #expect(after.trails == [1:[0,1]])
    }

    @Test func disablingClearsHistory() throws {
        let harness = try #require(GraphExecutionTestHarness())
        let trail = try node(harness)
        trail.inputPoints.value = try points([1], [0], harness)
        _ = try run(trail, time: 0, harness)
        try trail.disableExecution(renderer: harness.renderer)
        #expect(trail.outputPoints.value == nil)
        try trail.enableExecution(renderer: harness.renderer)
        trail.inputPoints.value = try points([1], [4], harness)
        #expect(try run(trail, time: 1, harness).trails == [1:[4]])
    }
    @Test func gpuStripsTessellateWithoutConnectingParticles() throws {
        let harness = try #require(GraphExecutionTestHarness())
        let trail = try node(harness)
        trail.inputPoints.value = try points([1,2], [0,10], harness)
        _ = try run(trail, time: 0, harness)
        trail.inputPoints.value = try points([1,2], [1,11], harness)
        _ = try run(trail, time: 1, harness)
        let input = try #require(trail.outputPoints.value)
        #expect(Stroke.strokes(from: input, style: .init(), closesAll: false) == nil)
        let geometry = Geometry(context: harness.context, points: input, primitiveType: .lineStrip)
        geometry.update()
        #expect(geometry.drawArguments == nil)
        #expect(geometry.indexBuffer != nil)
        let kernel = ComputeKernel()
        kernel.compile(source: GPUStrokeTessellation.source, functionNames: GPUStrokeTessellation.functionNames, device: harness.context.device)
        let compiled = try #require(kernel.pipelines)
        let pipelines = try #require(GPUStrokeTessellation.Pipelines(compiled))
        let commands = try #require(harness.renderer.makeCommandBuffer())
        let output = try #require(try GPUStrokeTessellation.encode(points: input, style: .init(), options: .plain,
                                                              pipelines: pipelines, commandBuffer: commands, allocator: harness.context.gpuAllocator))
        let arguments = try #require(output.drawArguments)
        let copiedCount = try #require(harness.context.device.makeBuffer(length: 16, options: .storageModeShared))
        let copiedPositions = try #require(harness.context.device.makeBuffer(length: output.position.buffer.length, options: .storageModeShared))
        let blit = try #require(commands.makeBlitCommandEncoder())
        blit.copy(from: arguments.buffer, sourceOffset: arguments.offset, to: copiedCount, destinationOffset: 0, size: 16)
        blit.copy(from: output.position.buffer, sourceOffset: 0, to: copiedPositions, destinationOffset: 0, size: copiedPositions.length)
        blit.endEncoding()
        commands.commit(); commands.waitUntilCompleted()
        #expect(commands.status == .completed)
        let count = Int(copiedCount.contents().load(as: UInt32.self))
        #expect(count == 12)
        for vertex in stride(from: 0, to: count, by: 3) {
            let xs = (vertex..<vertex+3).map { copiedPositions.contents().advanced(by: $0 * 16).load(as: Float.self) }
            #expect((xs.max() ?? 0) - (xs.min() ?? 0) <= 1.01)
        }
    }

    @Test func rejectsMissingIDAndRestartsAfterSettingsChange() throws {
        let harness = try #require(GraphExecutionTestHarness())
        let trail = try node(harness)
        trail.inputPoints.value = try Satin.Points(positions: [[0,0,0]], allocator: harness.context.gpuAllocator)
        let commands = try #require(harness.renderer.makeCommandBuffer())
        #expect(throws: (any Error).self) {
            try trail.execute(renderer: harness.renderer, executionInfo: harness.makeExecutionInfo(), renderPassDescriptor: MTLRenderPassDescriptor(), commandBuffer: commands)
        }
        #expect(trail.outputPoints.value == nil)
        #expect(!trail.deriveStatuses().isEmpty)
        commands.commit(); commands.waitUntilCompleted()
        trail.inputPoints.value = try points([1], [0], harness)
        _ = try run(trail, time: 1, harness)
        let portIDs = trail.ports.map(\.id)
        trail.setSettings(ParticleTrailSettings(idAttribute: "ID", maximumSamples: 8, maximumParticles: 2, missingParticles: .remove))
        #expect(trail.ports.map(\.id) == portIDs)
        trail.inputPoints.value = try points([1], [5], harness)
        #expect(try run(trail, time: 2, harness).trails == [1:[5]])
    }

    @Test func unchangedEvaluationAndExpiredHistoryDoNoWork() throws {
        let harness = try #require(GraphExecutionTestHarness())
        let trail = try node(harness)
        trail.inputLifetime.value = 1
        trail.inputPoints.value = try points([1], [0], harness)
        _ = try run(trail, time: 0, harness)
        let first = try #require(trail.outputPoints.value).version
        _ = try run(trail, time: 0, harness)
        #expect(trail.outputPoints.value?.version == first)
        trail.inputRecord.value = false
        #expect(try run(trail, time: 1, harness).liveCount == 0)
        let empty = try #require(trail.outputPoints.value).version
        _ = try run(trail, time: 2, harness)
        #expect(trail.outputPoints.value?.version == empty)
    }

}
