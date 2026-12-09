//
//  StreamToImageNode.swift
//  Fabric
//

import Foundation
import Metal
import Satin
import simd

/// Writes a stream into a new image on the GPU, one element per pixel, in rows from the top left:
/// the inverse of Stream from Image.
public final class StreamToImageNode: StrategyNode
{
    override public class var name: String { "Stream to Image" }
    override public class var nodeType: Node.NodeType { .Streams }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String { "Writes Stream into a Width by Height image on the GPU, one element per pixel, in rows from the top left, as Stream from Image reads them. Float fills red, green and blue; Vector 2 red and green, blue 0; Vector 3 red, green and blue; each with alpha 1. Vector 4 fills all four. Pixels past the stream's last element are transparent black. The image holds 32-bit floats, so values outside 0 to 1 are kept. Choose the element type in Settings." }

    override public class var strategyOptions: [any NodeStrategyOption] { [PortType.Float, PortType.Vector2, PortType.Vector3, PortType.Vector4] }

    override public class func registerPorts(context: Context) -> [(name: String, port: Port)]
    {
        super.registerPorts(context: context) + [
            ("inputWidth", ParameterPort(parameter: IntParameter("Width", 256, 1, 8192, .inputfield, "Image width in pixels"))),
            ("inputHeight", ParameterPort(parameter: IntParameter("Height", 256, 1, 8192, .inputfield, "Image height in pixels"))),
            ("outputImage", NodePort<FabricImage>(name: "Image", kind: .Outlet, description: "Stream's elements as pixels, in rows from the top left")),
        ]
    }

    public var inputWidth: ParameterPort<Int> { port(named: "inputWidth") }
    public var inputHeight: ParameterPort<Int> { port(named: "inputHeight") }
    public var outputImage: NodePort<FabricImage> { port(named: "outputImage") }

    public var elementType: PortType { strategyOption(as: PortType.self) ?? .Float }

    private static let functionName = "streamToImageKernel"

    private let kernel = ComputeKernel()
    /// The kernel compiled, so the next execution writes whatever the inputs say.
    private var kernelChanged = true
    private lazy var placeholder: MTLBuffer? = context.device.makeBuffer(length: 16, options: .storageModeShared)
    private var layoutScratch = ContiguousArray<StreamKernel.Layout>()
    private var resolvedInput: (any GPUStreamPort)?

    override public func rebuildPorts(forStrategy strategy: (any NodeStrategyOption)?)
    {
        super.rebuildPorts(forStrategy: strategy)
        guard let elementType = strategy as? PortType else { return }

        addOrReplaceDynamicPortPreservingIdentity(name: "inputStream", displayName: "Stream", portType: .Stream(elementType: elementType),
                                                  kind: .Inlet, description: "The elements to write, one per pixel")

        let portOrder = ["inputStream", "inputWidth", "inputHeight", "outputImage"]
        let reordered: [Port] = portOrder.compactMap { name in let port: Port? = findPort(named: name); return port }
        if reordered.count == self.ports.count { reorderPorts(reordered) }

        let input: Port? = findPort(named: "inputStream")
        resolvedInput = input as? any GPUStreamPort

        if executionState != .disabled { compileKernel() }
    }

    // MARK: Kernel

    private func compileKernel()
    {
        kernel.compile(source: Self.kernelSource(for: elementType), functionNames: [Self.functionName], device: context.device)
        kernelChanged = true
        invalidatePresentation()
    }

    override public func enableExecution(renderer: GraphRenderer) throws
    {
        compileKernel()
        try super.enableExecution(renderer: renderer)
    }

    override public func disableExecution(renderer: GraphRenderer) throws
    {
        kernel.release()
        try super.disableExecution(renderer: renderer)
    }

    override public func deriveStatuses() -> [NodeStatus] { kernel.failure.map { [NodeStatus.error($0)] } ?? [] }

    /// The Metal expression making `value`, of `elementType`'s Metal type, a pixel.
    static func colorExpression(for elementType: PortType) -> String
    {
        switch elementType
        {
        case .Vector2: return "float4(value, 0.0, 1.0)"
        case .Vector3: return "float4(value, 1.0)"
        case .Vector4: return "value"
        default: return "float4(float3(value), 1.0)"
        }
    }

    static func kernelSource(for elementType: PortType) -> String
    {
        let fields = [StreamKernelField(name: "stream", elementType: elementType)]
        return """
        #include <metal_stdlib>
        using namespace metal;

        \(StreamKernel.preamble)

        \(StreamKernel.inputsStruct(named: "StreamToImageInputs", fields: fields))

        struct StreamToImageUniforms {
            uint width;
            uint height;
        };

        kernel void \(functionName)(texture2d<float, access::write> image [[texture(0)]],
            constant StreamToImageUniforms &uniforms [[buffer(0)]],
        \(StreamKernel.inputParameters(fields, firstBuffer: 2))
            uint2 pixel [[thread_position_in_grid]]) {
        \(StreamKernel.inputsInitializer(structName: "StreamToImageInputs", fields: fields))
            if (pixel.x >= uniforms.width || pixel.y >= uniforms.height) { return; }
            const uint id = pixel.y * uniforms.width + pixel.x;
            float4 color = float4(0.0);
            if (id < inputs.stream.count()) {
                const \(StreamKernel.metalType(elementType)) value = inputs.stream.read(id);
                color = \(colorExpression(for: elementType));
            }
            image.write(color, pixel);
        }
        """
    }

    private struct Uniforms
    {
        var width: UInt32
        var height: UInt32
    }

    // MARK: Execute

    override public func execute(renderer: GraphRenderer,
                                 executionInfo: GraphExecutionInfo,
                                 renderPassDescriptor: MTLRenderPassDescriptor,
                                 commandBuffer: MTLCommandBuffer) throws
    {
        let kernelJustChanged = kernelChanged
        kernelChanged = false
        let inputsChanged = ports.contains { $0.kind == .Inlet && $0.valueDidChange }
        guard kernelJustChanged || inputsChanged else { return }

        guard let stream = resolvedInput?.currentStream, let pipeline = kernel.pipelines?.first, let placeholder else
        {
            outputImage.send(nil)
            return
        }

        let width = min(max(inputWidth.value ?? 256, 1), 8192)
        let height = min(max(inputHeight.value ?? 256, 1), 8192)
        // A new image each time: an image once sent never changes, and its memory comes from the heap.
        let image = try renderer.newImage(withWidth: width, height: height, format: .rgba32Float)

        guard let encoder = commandBuffer.makeComputeCommandEncoder() else
        {
            throw FabricError(.execution(.gpu), severity: .recoverable, message: "Unable to encode Stream to Image")
        }
        encoder.label = "Stream to Image"
        var uniforms = Uniforms(width: UInt32(width), height: UInt32(height))
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(image.texture, index: 0)
        encoder.setBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
        StreamKernel.bind(streams: [stream], encoder: encoder, firstBuffer: 2, placeholder: placeholder, layouts: &layoutScratch)
        let threadgroupWidth = pipeline.threadExecutionWidth
        let threadgroupHeight = max(pipeline.maxTotalThreadsPerThreadgroup / threadgroupWidth, 1)
        encoder.dispatchThreads(MTLSize(width: width, height: height, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: threadgroupWidth, height: threadgroupHeight, depth: 1))
        encoder.endEncoding()

        outputImage.send(image)
    }
}
