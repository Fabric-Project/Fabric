import XCTest
import Metal
import MetalPerformanceShaders
import Satin
@testable import Fabric

final class InstancingInvestigationTests: XCTestCase {
    func testSkullGraph() throws {
        let context = try GraphBenchmark.makeEditorContext()
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appending(path: "Fabric-Samples/Samples/7 - Particles/Random Connected Matrix Geometry copy.fabric")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: url.path(percentEncoded: false)),
                          "Fabric-Samples is not checked out, or lacks this sample: \(url.path(percentEncoded: false))")
        let graph = try GraphBenchmark.loadGraph(at: url, context: context)
        let subgraph = try XCTUnwrap(graph.nodes.compactMap { $0 as? SubgraphNode }.first).subGraph
        print("INVESTIGATION decode root",graph.droppedConnectionDiagnostics,graph.droppedPortStateDiagnostics)
        print("INVESTIGATION decode inner",subgraph.droppedConnectionDiagnostics,subgraph.droppedPortStateDiagnostics)
        let model = try XCTUnwrap(subgraph.nodes.compactMap { $0 as? InstancedModelMeshNode }.first)
        let compact = try XCTUnwrap(subgraph.nodes.compactMap { $0 as? StreamCompactNode }.first)
        let distance = try XCTUnwrap(subgraph.nodes.compactMap { $0 as? StreamDistanceMatrixNode }.first)
        let compare = StreamCompareNode(context: context)
        let b: ParameterPort<Float> = compare.port(named: "inputBValue")
        b.value = 0.81
        subgraph.addNode(compare)
        subgraph.disconnectAll(from: compact.inputKeep)
        subgraph.connect(distance.port(named: "outputDistances"), to: compare.port(named: "inputA"))
        subgraph.connect(compare.port(named: "outputStream"), to: compact.inputKeep)
        let renderer = GraphRenderer(context: context, graph: graph)
        let errors = RecordingErrorDelegate()
        renderer.errorDelegate = errors
        let width = 2550, height = 1764
        renderer.resize(size: (Float(width),Float(height)), scaleFactor: 1)
        try renderer.startExecution()
        defer { try? renderer.stopExecution(); try? renderer.disableExecution(); renderer.teardown() }
        func texture(_ format: MTLPixelFormat, _ storage: MTLStorageMode) throws -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
            d.usage = [.renderTarget,.shaderRead]; d.storageMode = storage
            return try XCTUnwrap(context.device.makeTexture(descriptor: d))
        }
        let pass = MTLRenderPassDescriptor()
        let color = try texture(context.colorPixelFormat,.shared)
        pass.colorAttachments[0].texture = color
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.depthAttachment.texture = try texture(context.depthPixelFormat,.private)
        pass.depthAttachment.loadAction = .clear; pass.depthAttachment.clearDepth = 1
        pass.stencilAttachment.texture = try texture(context.stencilPixelFormat,.private)
        pass.stencilAttachment.loadAction = .clear
        var frame = 0
        func run() throws -> (Double,Double) {
            try autoreleasepool {
                let commands = try XCTUnwrap(renderer.makeCommandBuffer() as? MPSCommandBuffer)
                let start = ProcessInfo.processInfo.systemUptime
                let time = Double(frame)/60
                let timing = GraphExecutionTiming(time: time, deltaTime: 1/60, displayTime: time, systemTime: time, hostMediaTime: time, frameNumber: frame)
                try renderer.executeAndDraw(executionInfo: GraphExecutionInfo(timing: timing, iterationInfo: nil, eventInfo: nil), renderPassDescriptor: pass, commandBuffer: commands)
                commands.commit()
                let cpu = (ProcessInfo.processInfo.systemUptime-start)*1000
                commands.waitUntilCompleted()
                XCTAssertEqual(commands.status,.completed, "\(String(describing: commands.error))")
                frame += 1
                return (cpu,(commands.rootCommandBuffer.gpuEndTime-commands.rootCommandBuffer.gpuStartTime)*1000)
            }
        }
        for _ in 0..<10 { _ = try run() }
        let parts = try XCTUnwrap(model.getObject()).getChildren(true).compactMap { $0 as? InstancedMesh }
        print("INVESTIGATION parts",parts.count,"count",String(describing:model.inputTransforms.value?.count))
        XCTAssertFalse(parts.isEmpty)
        for round in 0..<2 {
            for mode in ["baseline","no-model-shadows","no-model","baseline"] {
                model.inputVisible.value = mode != "no-model"
                model.inputCastsShadow.value = mode != "no-model-shadows"
                for _ in 0..<3 { _ = try run() }
                var cpu:[Double]=[], gpu:[Double]=[]
                for _ in 0..<25 { let result = try run();cpu.append(result.0);gpu.append(result.1) }
                print("INVESTIGATION",round,mode,"cpu_ms",cpu.sorted()[12],"gpu_ms",gpu.sorted()[12])
            }
        }
        print("INVESTIGATION errors",errors.reportedErrors)
        for node in subgraph.nodes {
            let statuses=node.deriveStatuses()
            if !statuses.isEmpty { print("INVESTIGATION status",node.title,statuses) }
        }
        XCTAssertTrue(errors.reportedErrors.isEmpty)
        var pixel = [UInt16](repeating:0,count:4)
        color.getBytes(&pixel,bytesPerRow:8,from:MTLRegionMake2D(width/2,height/2,1,1),mipmapLevel:0)
        print("INVESTIGATION centerPixel",pixel)
    }
}
