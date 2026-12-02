import Metal
import Satin
import simd

/// Mutable GPU history belongs to one node. Publications never alias this storage.
final class ParticleTrailHistory {
    static let functions = ["trailMatch", "trailUpdate", "trailSpawn", "trailRanges", "trailPublish"]
    private struct Scratch {
        let hashCapacity: Int
        let particleCapacity: Int
        let keys: MTLBuffer
        let sourceIndices: MTLBuffer
        let matched: MTLBuffer
        let freeSlots: MTLBuffer
        let freeCount: MTLBuffer
    }
    private var scratch: Scratch?
    private var histories: MTLBuffer?
    private var samples: MTLBuffer?
    private var needsInitialization = true
    private var allocatedParticles = 0
    private var allocatedSamples = 0

    func reset() {
        needsInitialization = true
        scratch = nil
        histories = nil
        samples = nil
        allocatedParticles = 0
        allocatedSamples = 0
    }

    private struct Uniforms {
        var inputCount: UInt32
        var hashCapacity: UInt32
        var particleCapacity: UInt32
        var maximumSamples: UInt32
        var hasGPUCount: UInt32
        var record: UInt32
        var removeMissing: UInt32
        var reserved: UInt32 = 0
        var time: Float
        var lifetime: Float
        var minimumDistance: Float
        var padding: Float = 0
        var positionLayout: SIMD4<UInt32>
        var idLayout: SIMD4<UInt32>
        var colorLayout: SIMD4<UInt32>
        var sizeLayout: SIMD4<UInt32>
    }

    private func layout(_ attribute: PublishedAttribute?, components: Int, id: Bool = false) throws -> SIMD4<UInt32> {
        guard let attribute else { return .zero }
        let layout = attribute.layout
        let scalar: UInt32
        switch layout.scalar {
        case .float32: scalar = 0
        case .float16 where !id: scalar = 1
        case .int32 where id: scalar = 2
        case .uint32 where id: scalar = 3
        default: throw problem("Particle Trail needs floating-point positions, colors and sizes, and float32, int32 or uint32 IDs")
        }
        guard layout.components == components, layout.byteStride <= Int(UInt32.max), layout.byteOffset <= Int(UInt32.max),
              layout.byteStride > 0,
              attribute.count <= (Int(UInt32.max) - layout.byteOffset) / layout.byteStride,
              layout.byteStride % layout.scalar.byteSize == 0, layout.byteOffset % layout.scalar.byteSize == 0 else {
            throw problem("Particle Trail received an unsupported attribute layout")
        }
        return SIMD4(UInt32(layout.byteOffset), UInt32(layout.byteStride), scalar, UInt32(components))
    }

    private func problem(_ message: String) -> FabricError {
        FabricError(.execution(.failed), severity: .recoverable, message: message)
    }

    func encode(points: Satin.Points?, settings: ParticleTrailSettings, time: Float, lifetime: Float,
                minimumDistance: Float, record: Bool, pipelines: [MTLComputePipelineState],
                context: Context, commandBuffer: MTLCommandBuffer) throws -> Satin.Points {
        let id = points?.attribute(.custom(settings.idAttribute))
        guard points == nil || points?.count == 0 || id != nil else { throw problem("Particle Trail needs the \(settings.idAttribute) attribute: a stable, unique particle ID") }
        let positionLayout = try layout(points?.position, components: 3)
        let idLayout = try layout(id, components: 1, id: true)
        let colorLayout = try layout(points?.attribute(.color), components: 4)
        let sizeLayout = try layout(points?.attribute(.size), components: 1)
        let inputCount = points?.count ?? 0
        // Bounded hash storage, and integer arithmetic representable in Metal's uint indexing.
        guard inputCount <= 8_388_608 else { throw problem("Particle Trail accepts at most 8,388,608 input slots") }
        var hashCapacity = 2
        while hashCapacity < inputCount * 2 { hashCapacity *= 2 }
        let particles = settings.maximumParticles
        let maximumSamples = settings.maximumSamples
        let capacity = particles * maximumSamples
        let allocator = context.gpuAllocator
        if histories == nil || allocatedParticles != particles || allocatedSamples != maximumSamples {
            let historyLength = particles * 16
            let sampleLength = capacity * 48
            guard sampleLength <= context.device.maxBufferLength,
                  let newHistories = context.device.makeBuffer(length: historyLength, options: .storageModePrivate),
                  let newSamples = context.device.makeBuffer(length: sampleLength, options: .storageModePrivate) else {
                throw problem("Particle Trail cannot allocate history; reduce Maximum Particles or Maximum Samples")
            }
            histories = newHistories
            samples = newSamples
            allocatedParticles = particles
            allocatedSamples = maximumSamples
            needsInitialization = true
        }
        guard let histories, let samples else { throw problem("Particle Trail history is unavailable") }
        func buffer(_ length: Int, _ label: String) throws -> MTLBuffer {
            try allocator.makeBuffer(length: max(length, 16), memoryClass: .gpuOnly, label: "Trail \(label)")
        }
        // Scratch is private to the history; tracked resources serialize its reuse even when
        // successive evaluations share a command buffer or earlier frames are still in flight.
        if scratch?.hashCapacity != hashCapacity || scratch?.particleCapacity != particles {
            scratch = try Scratch(hashCapacity: hashCapacity, particleCapacity: particles,
                                  keys: buffer(hashCapacity * 4, "ID Table"),
                                  sourceIndices: buffer(hashCapacity * 4, "Source Indices"),
                                  matched: buffer(hashCapacity * 4, "Matched"),
                                  freeSlots: buffer(particles * 4, "Free Slots"),
                                  freeCount: buffer(4, "Free Count"))
        }
        guard let scratch else { throw problem("Particle Trail scratch storage is unavailable") }
        let keys = scratch.keys
        let sourceIndices = scratch.sourceIndices
        let matched = scratch.matched
        let freeSlots = scratch.freeSlots
        let freeCount = scratch.freeCount
        let strips = try buffer(particles * 16, "Strips")
        let positions = try buffer(capacity * 16, "Positions")
        let colors = try buffer(capacity * 16, "Colors")
        let sizes = try buffer(capacity * 4, "Sizes")
        let ages = try buffer(capacity * 4, "Ages")
        let progress = try buffer(capacity * 4, "Progress")
        let ids = try buffer(capacity * 4, "IDs")
        let indices = try buffer((capacity + particles) * 4, "Indices")
        let arguments = try buffer(16, "Count")
        guard let blit = commandBuffer.makeBlitCommandEncoder() else { throw problem("Unable to initialize Particle Trail") }
        if needsInitialization { blit.fill(buffer: histories, range: 0..<histories.length, value: 0) }
        blit.fill(buffer: keys, range: 0..<keys.length, value: 255)
        blit.fill(buffer: sourceIndices, range: 0..<sourceIndices.length, value: 255)
        blit.fill(buffer: matched, range: 0..<matched.length, value: 0)
        blit.fill(buffer: freeCount, range: 0..<freeCount.length, value: 0)
        blit.endEncoding()

        var uniforms = Uniforms(inputCount: UInt32(inputCount), hashCapacity: UInt32(hashCapacity),
                                particleCapacity: UInt32(particles), maximumSamples: UInt32(maximumSamples),
                                hasGPUCount: points?.drawArguments == nil ? 0 : 1, record: record ? 1 : 0,
                                removeMissing: settings.missingParticles == .remove ? 1 : 0,
                                time: time, lifetime: lifetime, minimumDistance: minimumDistance,
                                positionLayout: positionLayout, idLayout: idLayout, colorLayout: colorLayout, sizeLayout: sizeLayout)
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else { throw problem("Unable to encode Particle Trail") }
        encoder.label = "Particle Trail"
        encoder.setBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
        let buffers: [MTLBuffer] = [points?.position.buffer ?? keys, id?.buffer ?? keys,
                                   points?.attribute(.color)?.buffer ?? keys, points?.attribute(.size)?.buffer ?? keys,
                                   points?.drawArguments?.buffer ?? keys, keys, sourceIndices, matched, freeSlots, freeCount,
                                   histories, samples, strips, positions, colors, sizes, ages, progress, ids, indices, arguments]
        for (index, buffer) in buffers.enumerated() {
            encoder.setBuffer(buffer, offset: index == 4 ? (points?.drawArguments?.offset ?? 0) : 0, index: index + 1)
        }
        if inputCount > 0 { BaseGPUPointsNode.dispatchPerPoint(encoder, pipeline: pipelines[0], count: inputCount) }
        BaseGPUPointsNode.dispatchPerPoint(encoder, pipeline: pipelines[1], count: particles)
        BaseGPUPointsNode.dispatchPerPoint(encoder, pipeline: pipelines[2], count: hashCapacity)
        BaseGPUPointsNode.dispatchPerPoint(encoder, pipeline: pipelines[3], count: 1)
        BaseGPUPointsNode.dispatchPerPoint(encoder, pipeline: pipelines[4], count: capacity + particles)
        encoder.endEncoding()
        needsInitialization = false

        func attribute(_ buffer: MTLBuffer, components: Int, stride: Int, scalar: AttributeScalar = .float32) -> PublishedAttribute {
            PublishedAttribute(adopting: buffer, layout: AttributeLayout(scalar: scalar, components: components, byteOffset: 0, byteStride: stride), count: capacity)
        }
        return try Satin.Points(attributes: [(.position, attribute(positions, components: 3, stride: 16)),
                                            (.color, attribute(colors, components: 4, stride: 16)),
                                            (.size, attribute(sizes, components: 1, stride: 4)),
                                            (.custom(settings.idAttribute), attribute(ids, components: 1, stride: 4, scalar: .int32)),
                                            (.custom("Trail Age"), attribute(ages, components: 1, stride: 4)),
                                            (.custom("Trail Progress"), attribute(progress, components: 1, stride: 4))],
                                topology: .gpuStrips(try GPUPointStrips(records: strips, count: particles, indices: indices, indexCount: capacity + particles)),
                                bounds: .unknown, drawArguments: try PointsDrawArguments(buffer: arguments, offset: 0))
    }
}
