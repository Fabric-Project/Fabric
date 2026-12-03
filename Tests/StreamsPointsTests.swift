import Testing
import Foundation
import Metal
import simd
@testable import Fabric
import Satin

@Suite("Streams and Points")
struct StreamsPointsTests
{
    private func port<Value>(_ node: Node, _ name: String, as _: Value.Type) throws -> NodePort<Value>
    {
        try #require(node.findPort(named: name) as NodePort<Value>?)
    }

    private func stream<Element: GPUStreamElement>(_ values: ContiguousArray<Element>, _ harness: GraphExecutionTestHarness) throws -> GPUStream<Element>
    {
        try GPUStream(attribute: try Element.publishStream(values, allocator: harness.context.gpuAllocator).attribute)
    }

    @Test("Points uses each stream's own buffer")
    func streamsBecomePointsWithoutCopying() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 64, renderHeight: 64) else { return }
        let node = ComposePointsNode(context: harness.context, settings: PointsSettings(
            hasNormals: false, hasColors: true, hasSizes: false, hasTexcoords: false, hasScales: false, hasRotations: false,
            customAttributes: [PointsCustomAttribute(name: "heat", components: 1)]))
        #expect(node.ports.map(\.name) == ["Positions", "Colors", "heat", "Points"])

        let positions = try stream(ContiguousArray([simd_float3(0, 0, 0), simd_float3(1, 0, 0), simd_float3(2, 0, 0)]), harness)
        let colors = try stream(ContiguousArray([simd_float4(1, 0, 0, 1), simd_float4(0, 1, 0, 1), simd_float4(0, 0, 1, 1)]), harness)
        let heat = try stream(ContiguousArray<Float>([0.1, 0.2, 0.3]), harness)
        node.inputPositions.value = positions
        try port(node, "inputColors", as: GPUStream<simd_float4>.self).value = colors
        try port(node, "inputCustom.heat.1", as: GPUStream<Float>.self).value = heat
        try harness.execute(node)

        let points = try #require(node.outputPoints.value)
        #expect(points.position === positions.attribute)
        #expect(points.attribute(.color) === colors.attribute)
        #expect(points.attribute(.custom("heat")) === heat.attribute)
        #expect(node.deriveStatuses().isEmpty)
    }

    @Test("Points refuses streams of different counts")
    func differentCountsAreAnError() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 64, renderHeight: 64) else { return }
        let node = ComposePointsNode(context: harness.context, settings: PointsSettings(
            hasNormals: false, hasColors: false, hasSizes: true, hasTexcoords: false, hasScales: false, hasRotations: false, customAttributes: []))
        node.inputPositions.value = try stream(ContiguousArray([simd_float3(0, 0, 0), simd_float3(1, 0, 0)]), harness)
        try port(node, "inputSizes", as: GPUStream<Float>.self).value = try stream(ContiguousArray<Float>([1, 2, 3]), harness)
        try harness.execute(node)

        #expect(node.outputPoints.value == nil)
        #expect(node.deriveStatuses().count == 1)
    }

    @Test("Points refuses a Positions stream that covers only part of its buffer")
    func partialPositionsAreAnError() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 64, renderHeight: 64) else { return }
        let node = ComposePointsNode(context: harness.context)
        let whole = try stream(ContiguousArray([simd_float3(0, 0, 0), simd_float3(1, 0, 0), simd_float3(2, 0, 0)]), harness)
        node.inputPositions.value = try GPUStream(attribute: whole.attribute, count: .known(2))
        try harness.execute(node)

        #expect(node.outputPoints.value == nil)
        #expect(node.deriveStatuses().count == 1)
    }

    @Test("A GPU count draws indirectly")
    func gpuCountDrawsIndirectly() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 64, renderHeight: 64) else { return }
        let arguments = try #require(harness.context.device.makeBuffer(length: 32, options: .storageModeShared))
        let positions = try stream(ContiguousArray([simd_float3(0, 0, 0), simd_float3(1, 0, 0), simd_float3(2, 0, 0)]), harness)
        let counted = try GPUStream<simd_float3>(attribute: positions.attribute, count: .gpu(try PointsDrawArguments(buffer: arguments, offset: 16), capacity: 3))

        let node = ComposePointsNode(context: harness.context)
        node.inputPositions.value = counted
        try harness.execute(node)
        let points = try #require(node.outputPoints.value)
        #expect(points.drawArguments?.buffer === arguments)
        #expect(points.drawArguments?.offset == 16)

        // A different count reference on another stream is a different count.
        let colors = try GPUStream<simd_float4>(attribute: try stream(ContiguousArray(repeating: simd_float4(1, 1, 1, 1), count: 3), harness).attribute,
                                   count: .gpu(try PointsDrawArguments(buffer: arguments, offset: 0), capacity: 3))
        let colored = ComposePointsNode(context: harness.context, settings: PointsSettings(
            hasNormals: false, hasColors: true, hasSizes: false, hasTexcoords: false, hasScales: false, hasRotations: false, customAttributes: []))
        colored.inputPositions.value = counted
        try port(colored, "inputColors", as: GPUStream<simd_float4>.self).value = colors
        try harness.execute(colored)
        #expect(colored.outputPoints.value == nil)
    }

    @Test("Points Decompose shares each attribute's buffer and keeps a GPU count")
    func pointsBecomeStreams() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 64, renderHeight: 64) else { return }
        let positions = try PublishedAttribute.publishing(ContiguousArray([simd_float3(0, 0, 0), simd_float3(1, 0, 0)]), scalar: .float32,
                                                          components: 3, allocator: harness.context.gpuAllocator)
        let colors = try PublishedAttribute.publishing(ContiguousArray([simd_float4(1, 0, 0, 1), simd_float4(0, 1, 0, 1)]), scalar: .float32,
                                                       components: 4, allocator: harness.context.gpuAllocator)
        let arguments = try #require(harness.context.device.makeBuffer(length: 16, options: .storageModeShared))
        let points = try Satin.Points(attributes: [(.position, positions), (.color, colors)], bounds: .unknown,
                                      drawArguments: try PointsDrawArguments(buffer: arguments, offset: 0))

        let node = DecomposePointsNode(context: harness.context, settings: PointsSettings(
            hasNormals: true, hasColors: true, hasSizes: false, hasTexcoords: false, hasScales: false, hasRotations: false, customAttributes: []))
        node.inputPoints.value = points
        try harness.execute(node)

        let positionStream = try #require(node.outputPositions.value)
        #expect(positionStream.attribute === positions)
        #expect(positionStream.count == .gpu(try PointsDrawArguments(buffer: arguments, offset: 0), capacity: 2))
        #expect(try port(node, "outputColors", as: GPUStream<simd_float4>.self).value?.attribute === colors)
        // The points carry no normals.
        #expect(try port(node, "outputNormals", as: GPUStream<simd_float3>.self).value == nil)
        #expect(node.deriveStatuses().isEmpty)
    }

    @Test("Points Decompose names an attribute whose layout isn't the type set for it")
    func mismatchedCustomAttributeWarns() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 64, renderHeight: 64) else { return }
        let positions = try PublishedAttribute.publishing(ContiguousArray([simd_float3(0, 0, 0)]), scalar: .float32,
                                                          components: 3, allocator: harness.context.gpuAllocator)
        let age = try PublishedAttribute.publishing(ContiguousArray([simd_float3(1, 2, 3)]), scalar: .float32,
                                                    components: 3, allocator: harness.context.gpuAllocator)
        let points = try Satin.Points(attributes: [(.position, positions), (.custom("age"), age)], bounds: .unknown)

        let node = DecomposePointsNode(context: harness.context, settings: PointsSettings(
            hasNormals: false, hasColors: false, hasSizes: false, hasTexcoords: false, hasScales: false, hasRotations: false,
            customAttributes: [PointsCustomAttribute(name: "age", components: 2)]))
        node.inputPoints.value = points
        try harness.execute(node)

        #expect(try port(node, "outputCustom.age.2", as: GPUStream<simd_float2>.self).value == nil)
        #expect(node.deriveStatuses().count == 1)
    }

    @Test("Points Decompose and back gives the same buffers")
    func roundTripKeepsBuffers() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 64, renderHeight: 64) else { return }
        let settings = PointsSettings(hasNormals: false, hasColors: false, hasSizes: true, hasTexcoords: false, hasScales: false, hasRotations: false, customAttributes: [])
        let source = ComposePointsNode(context: harness.context, settings: settings)
        source.inputPositions.value = try stream(ContiguousArray<simd_float3>([[0, 0, 0], [1, 0, 0], [2, 0, 0], [3, 0, 0]]), harness)
        try port(source, "inputSizes", as: GPUStream<Float>.self).value = try stream(ContiguousArray<Float>([1, 2, 3, 4]), harness)
        try harness.execute(source)
        let original = try #require(source.outputPoints.value)

        let split = DecomposePointsNode(context: harness.context, settings: settings)
        split.inputPoints.value = original
        try harness.execute(split)

        let rebuilt = ComposePointsNode(context: harness.context, settings: settings)
        rebuilt.inputPositions.value = split.outputPositions.value
        try port(rebuilt, "inputSizes", as: GPUStream<Float>.self).value = try port(split, "outputSizes", as: GPUStream<Float>.self).value
        try harness.execute(rebuilt)

        let points = try #require(rebuilt.outputPoints.value)
        #expect(points.position === original.position)
        #expect(points.attribute(.size) === original.attribute(.size))
    }

    @Test("Scales and rotations round-trip by their canonical names; spherical harmonics stay with the points")
    func scalesAndRotationsRoundTrip() throws
    {
        guard let harness = GraphExecutionTestHarness(renderWidth: 64, renderHeight: 64) else { return }
        let allocator = harness.context.gpuAllocator
        let positions = try PublishedAttribute.publishing(ContiguousArray([simd_float3(0, 0, 0), simd_float3(1, 0, 0)]), scalar: .float32,
                                                          components: 3, allocator: allocator)
        let scales = try PublishedAttribute.publishing(ContiguousArray([simd_float3(1, 2, 3), simd_float3(4, 5, 6)]), scalar: .float32,
                                                       components: 3, allocator: allocator)
        let rotations = try PublishedAttribute.publishing(ContiguousArray([simd_float4(0, 0, 0, 1), simd_float4(0, 0, 1, 0)]), scalar: .float32,
                                                          components: 4, allocator: allocator)
        // Degree 1: 3 RGB coefficients per point, wider than a stream.
        let harmonicsBuffer = try #require(harness.context.device.makeBuffer(length: 2 * 9 * 2, options: .storageModeShared))
        let harmonics = PublishedAttribute(adopting: harmonicsBuffer,
                                           layout: AttributeLayout(scalar: .float16, components: 9, byteOffset: 0, byteStride: 18), count: 2)
        let original = try Satin.Points(attributes: [(.position, positions), (.scale, scales), (.rotation, rotations), (.sh, harmonics)],
                                        bounds: .unknown)

        let settings = PointsSettings(hasNormals: false, hasColors: false, hasSizes: false, hasTexcoords: false, hasScales: true, hasRotations: true,
                                      customAttributes: [])
        let split = DecomposePointsNode(context: harness.context, settings: settings)
        split.inputPoints.value = original
        try harness.execute(split)
        #expect(try port(split, "outputScales", as: GPUStream<simd_float3>.self).value?.attribute === scales)
        #expect(try port(split, "outputRotations", as: GPUStream<simd_float4>.self).value?.attribute === rotations)
        #expect(split.deriveStatuses().contains { if case .warning = $0 { return true }; return false }, "says the SH can't be a stream")

        let rebuilt = ComposePointsNode(context: harness.context, settings: settings)
        rebuilt.inputPositions.value = split.outputPositions.value
        try port(rebuilt, "inputScales", as: GPUStream<simd_float3>.self).value = try port(split, "outputScales", as: GPUStream<simd_float3>.self).value
        try port(rebuilt, "inputRotations", as: GPUStream<simd_float4>.self).value = try port(split, "outputRotations", as: GPUStream<simd_float4>.self).value
        try harness.execute(rebuilt)

        let points = try #require(rebuilt.outputPoints.value)
        #expect(points.attribute(.scale) === scales)
        #expect(points.attribute(.rotation) === rotations)
        #expect(points.attribute(.sh) == nil)
    }
}
