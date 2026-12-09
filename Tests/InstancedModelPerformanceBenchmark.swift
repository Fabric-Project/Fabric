import Foundation
import Metal
import Satin
import simd
import XCTest
@testable import Fabric

/// Instanced Model Mesh's stream instancing against the CPU matrices it replaced, through
/// `GraphBenchmark` (Release numbers: `swift test -c release -Xswiftc -enable-testing`). The two run
/// interleaved in one session, at each instance count, with and without a shadow-casting light.
final class InstancedModelPerformanceBenchmark: XCTestCase
{
    private static let partCount = 24
    private static let instanceCounts = [100, 1_000, 10_000]

    /// Instanced Model Mesh placed as it was before transform streams: each part's matrices made on
    /// the CPU, inverse(P) × transform × P, once the model loads. The stream still connects, so the
    /// graph is the same; its GPU placement is replaced straight after.
    final class CPUMatrixInstancedModelMeshNode: InstancedModelMeshNode
    {
        var cpuTransforms: [simd_float4x4] = []
        private var placedModel: Object?

        override public func execute(renderer: GraphRenderer,
                                     executionInfo: GraphExecutionInfo,
                                     renderPassDescriptor: MTLRenderPassDescriptor,
                                     commandBuffer: MTLCommandBuffer) throws
        {
            try super.execute(renderer: renderer, executionInfo: executionInfo, renderPassDescriptor: renderPassDescriptor, commandBuffer: commandBuffer)
            guard let model = getObject(), model !== placedModel else { return }
            placedModel = model
            for case let part as InstancedMesh in model.getChildren(true)
            {
                let partInModel = model.worldMatrixInverse * part.worldMatrix
                let modelToPart = partInModel.inverse
                part.setInstanceMatrices(cpuTransforms.map { modelToPart * $0 * partInModel })
                part.drawCount = cpuTransforms.count
            }
        }
    }

    /// `partCount` cubes in a ring, each its own mesh placed by its own transform.
    private static func ringOfCubesUSDA() -> String
    {
        let corners = "[(-0.1, -0.1, -0.1), (0.1, -0.1, -0.1), (0.1, 0.1, -0.1), (-0.1, 0.1, -0.1), (-0.1, -0.1, 0.1), (0.1, -0.1, 0.1), (0.1, 0.1, 0.1), (-0.1, 0.1, 0.1)]"
        let faces = "[0, 3, 2, 1, 4, 5, 6, 7, 0, 1, 5, 4, 2, 3, 7, 6, 1, 2, 6, 5, 0, 4, 7, 3]"
        let parts = (0 ..< partCount).map { part -> String in
            let angle = Float(part) / Float(partCount) * 2 * .pi
            return """
                    def Mesh "Part\(part)"
                    {
                        double3 xformOp:translate = (\(cos(angle)), \(sin(angle)), 0)
                        uniform token[] xformOpOrder = ["xformOp:translate"]
                        int[] faceVertexCounts = [4, 4, 4, 4, 4, 4]
                        int[] faceVertexIndices = \(faces)
                        point3f[] points = \(corners)
                    }
            """
        }
        return """
            #usda 1.0

            def Xform "Root"
            {
            \(parts.joined(separator: "\n"))
            }
            """
    }

    /// `count` transforms in a square grid across the view, each scaling the fitted model to its cell.
    private static func gridTransforms(count: Int) -> ContiguousArray<simd_float4x4>
    {
        let side = Int(Float(count).squareRoot().rounded(.up))
        let cell = 1.8 / Float(side)
        return ContiguousArray((0 ..< count).map { index -> simd_float4x4 in
            let x = -0.9 + (Float(index % side) + 0.5) * cell
            let y = -0.9 + (Float(index / side) + 0.5) * cell
            var transform = simd_float4x4(diagonal: simd_float4(cell, cell, cell, 1))
            transform.columns.3 = simd_float4(x, y, 0, 1)
            return transform
        })
    }

    private func makeGraph(context: Context, modelURL: URL, instanceCount: Int, cpuMatrices: Bool, shadows: Bool) throws -> Graph
    {
        let graph = Graph(context: context)
        let transforms = Self.gridTransforms(count: instanceCount)

        let stream = ArrayToStreamNode(context: context, strategy: PortType.Transform)
        let array: NodePort<ContiguousArray<simd_float4x4>> = try XCTUnwrap(stream.findPort(named: "inputArray"))
        array.value = transforms
        let streamOutput: NodePort<GPUStream<simd_float4x4>> = try XCTUnwrap(stream.findPort(named: "outputStream"))

        let model: InstancedModelMeshNode
        if cpuMatrices
        {
            let cpu = CPUMatrixInstancedModelMeshNode(context: context)
            cpu.cpuTransforms = Array(transforms)
            model = cpu
        }
        else
        {
            model = InstancedModelMeshNode(context: context)
        }
        model.inputFilePathParam.value = modelURL.path
        model.inputCenterAndFit.value = true

        graph.addNode(stream)
        graph.addNode(model)
        graph.connect(streamOutput, to: model.inputTransforms)

        if shadows
        {
            let light = DirectionalLightNode(context: context)
            light.inputPosition.value = simd_float3(1, 2, 3)
            graph.addNode(light)
        }
        return graph
    }

    func testInstancedModelCPUMatricesAgainstStream() throws
    {
        try XCTSkipUnless(MTLCreateSystemDefaultDevice() != nil, "Metal is unavailable.")
        let folder = FileManager.default.temporaryDirectory.appending(path: "InstancedModelPerformanceBenchmark-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let modelURL = folder.appending(path: "ring.usda")
        try Self.ringOfCubesUSDA().write(to: modelURL, atomically: true, encoding: .utf8)

        for shadows in [false, true]
        {
            for instanceCount in Self.instanceCounts
            {
                // Interleaved: separate sessions swing too far to compare.
                for cpuMatrices in [true, false]
                {
                    let context = try GraphBenchmark.makeEditorContext()
                    let graph = try makeGraph(context: context, modelURL: modelURL, instanceCount: instanceCount,
                                              cpuMatrices: cpuMatrices, shadows: shadows)
                    let label = "Instanced Model \(Self.partCount) parts, \(instanceCount) \(cpuMatrices ? "CPU matrices" : "stream")\(shadows ? ", shadows" : "")"
                    try GraphBenchmark.run(graph: graph, label: label, context: context)
                }
            }
        }
    }
}
