//
//  StreamOperationKernel.swift
//  Fabric
//

import Foundation
import Metal
import Satin
import simd

/// A compute kernel that writes one output stream, one element per thread, from the streams it reads:
/// what Stream Interpolate, Stream Random and Stream Noise run, and the operand nodes, such as Stream Math, generate their kernels with. Its kernel takes
/// the node's uniforms at buffer 0, the output at buffer 1, and the inputs from buffer 2, as
/// `source` lays them out. The node compiles it when it is enabled or its element type changes,
/// never from `execute`.
final class StreamOperationKernel
{
    static let functionName = "streamOperationKernel"
    /// Writes the inputs' count by `FabricCountRule`, for counts only the GPU can compare.
    static let countFunctionName = "streamOperationCount"

    /// Where the count kernel takes the output capacity it clamps to: after the inputs, their data
    /// and count buffers and their layouts.
    private static func capacityBufferIndex(inputCount: Int) -> Int
    {
        2 + 2 * inputCount + (inputCount > 0 ? 1 : 0)
    }

    /// Encodes `countFunctionName` writing the inputs' count into `record`, clamped to `capacity`,
    /// for any kernel built by `source`, with its `inputCount` inputs already bound.
    static func encodeCount(into record: MTLBuffer, capacity: Int, inputCount: Int, pipeline: MTLComputePipelineState,
                            encoder: MTLComputeCommandEncoder)
    {
        encoder.setComputePipelineState(pipeline)
        encoder.setBuffer(record, offset: 0, index: 1)
        var outputCapacity = UInt32(capacity)
        encoder.setBytes(&outputCapacity, length: MemoryLayout<UInt32>.stride, index: capacityBufferIndex(inputCount: inputCount))
        encoder.dispatchThreads(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
    }

    private let kernel = ComputeKernel()
    /// Binds a missing input with no elements.
    private var placeholder: MTLBuffer?
    /// Scratch kept across executions, so binding allocates nothing once it has grown.
    private var layoutScratch = ContiguousArray<StreamKernel.Layout>()
    private let emptyStreams = EmptyStreamCache()

    /// What the last compile reported, or nil when it compiled.
    var failure: String? { kernel.failure }

    func compile(source: String, device: MTLDevice)
    {
        kernel.compile(source: source, functionNames: [Self.functionName, Self.countFunctionName], device: device)
        if placeholder == nil { placeholder = device.makeBuffer(length: 16, options: .storageModeShared) }
    }

    /// Drops the compiled kernel, for a node that is disabled.
    func release()
    {
        kernel.release()
    }

    /// Writes the inputs' combined count of elements of `outputType` into a new buffer and sends it on
    /// `output` with that count, a GPU-written one included. A count only the GPU can tell (`count`
    /// nil) is written by the count kernel first, from every input, so only nodes that read every
    /// input element by element pass one. With no elements it sends an empty stream and dispatches
    /// nothing; with no compiled kernel, `output` is cleared.
    func encode<Uniforms>(uniforms: inout Uniforms,
                          inputs: [(any GPUStreamPort)?],
                          count combined: GPUStreamCount.Combined,
                          outputType: PortType,
                          output: any GPUStreamPort,
                          label: String,
                          commandBuffer: MTLCommandBuffer,
                          allocator: GPUAllocator) throws
    {
        guard let pipelines = kernel.pipelines, pipelines.count == 2, let placeholder else
        {
            output.clearStream()
            return
        }
        let capacity = combined.capacity
        let knownCount = combined.count

        let storage = StreamKernel.outputStorage(outputType)
        let layout = AttributeLayout(scalar: storage.scalar, components: storage.components, byteOffset: 0, byteStride: storage.byteStride)

        // Empty is a stream, not a missing one: send one with no elements, the same each time.
        guard capacity > 0 else
        {
            try emptyStreams.send(layout: layout, to: output, count: knownCount ?? .known(0), placeholder: placeholder)
            return
        }

        let buffer = try allocator.makeBuffer(length: capacity * storage.byteStride, memoryClass: .gpuOnly, label: label)
        // Only the GPU can compare the inputs' counts: it writes the count the output has.
        let record = knownCount == nil ? try StreamList.makeCountBuffer(allocator: allocator, label: label + " Count") : nil

        // A fresh buffer holds nothing until the kernel runs, so with no encoder nothing is published.
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else
        {
            throw FabricError(.execution(.gpu), severity: .recoverable, message: "Unable to encode \(label)")
        }
        encoder.label = label
        encoder.setBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
        StreamKernel.bind(streams: inputs.map { $0?.currentStream }, encoder: encoder, firstBuffer: 2, placeholder: placeholder, layouts: &layoutScratch)
        if let record
        {
            Self.encodeCount(into: record, capacity: capacity, inputCount: inputs.count, pipeline: pipelines[1], encoder: encoder)
        }
        encoder.setBuffer(buffer, offset: 0, index: 1)
        BaseGPUPointsNode.dispatchPerPoint(encoder, pipeline: pipelines[0], count: capacity)
        encoder.endEncoding()

        let count: GPUStreamCount
        if let record
        {
            count = .gpu(try DrawArguments(buffer: record, offset: 0), capacity: capacity)
        }
        else
        {
            count = knownCount ?? .known(capacity)
        }
        try output.sendStream(attribute: PublishedAttribute(adopting: buffer, layout: layout, count: capacity), count: count)
    }

    // MARK: Source

    /// A kernel that reads `inputs` as `inputs.<name>`, takes `uniforms` (a Metal struct named
    /// `StreamOperationUniforms` whose first member is `uint count`), runs `body` for each element
    /// below that count, and stores the `value` it assigns, of `outputType`'s Metal type.
    static func source(inputs: [StreamKernelField], uniforms: String, helpers: String, outputType: PortType, body: String) -> String
    {
        let storage = StreamKernel.outputStorage(outputType)
        return """
        #include <metal_stdlib>
        using namespace metal;

        \(StreamKernel.preamble)

        \(StreamKernel.inputsStruct(named: "StreamOperationInputs", fields: inputs))

        \(uniforms)

        \(operandHelper)

        \(helpers)

        kernel void \(functionName)(constant StreamOperationUniforms &uniforms [[buffer(0)]],
            device \(storage.bufferType) *result [[buffer(1)]],
        \(StreamKernel.inputParameters(inputs, firstBuffer: 2))
            uint id [[thread_position_in_grid]]) {
        \(StreamKernel.inputsInitializer(structName: "StreamOperationInputs", fields: inputs))
            if (id >= uniforms.count) { return; }
            \(StreamKernel.metalType(outputType)) value;
        \(body)
            result[id] = \(storage.store("value"));
        }

        // The count of every input by FabricCountRule, the longest, as a draw record, clamped to the
        // output's capacity. Asked for only when the inputs' counts are ones only the GPU can tell,
        // so only by nodes that read every input element by element.
        kernel void \(countFunctionName)(device uint *record [[buffer(1)]],
        \(StreamKernel.inputParameters(inputs, firstBuffer: 2))
            constant uint &capacity [[buffer(\(capacityBufferIndex(inputCount: inputs.count)))]],
            uint id [[thread_position_in_grid]]) {
        \(StreamKernel.inputsInitializer(structName: "StreamOperationInputs", fields: inputs))
            if (id != 0) { return; }
            FabricCountRule rule;
        \(inputs.map { "    rule.add(inputs.\($0.name).stream);" }.joined(separator: "\n"))
            fabricWriteCount(record, min(rule.result(), capacity));
        }
        """
    }

    /// `fabricOperand(stream, id, constant)`: the stream's element `id` read as `fabricRepeatLast`
    /// does, its last element past its end, and `constant` when it has none, which is how an unwired
    /// stream input falls back to its value.
    private static let operandHelper = """
    template <typename Stream, typename Value>
    Value fabricOperand(thread const Stream &stream, uint id, Value constantValue) {
        return stream.count() > 0 ? Value(fabricRepeatLast(stream, id)) : constantValue;
    }
    """

    /// Finite, normalized inverse-transpose direction; degenerate normals become zero.
    static let normalTransformHelper = """
        inline float3 fabricTransformNormal(float4x4 transformMatrix, float3 normal) {
            const float3 column0 = transformMatrix[0].xyz;
            const float3 column1 = transformMatrix[1].xyz;
            const float3 column2 = transformMatrix[2].xyz;
            const float3 cofactor0 = cross(column1, column2);
            const float3 cofactor1 = cross(column2, column0);
            const float3 cofactor2 = cross(column0, column1);
            const float determinant = dot(column0, cofactor0);
            const float3 transformed = (cofactor0 * normal.x + cofactor1 * normal.y + cofactor2 * normal.z) * sign(determinant);
            const float transformedLength = length(transformed);
            return transformedLength > 0.0 && isfinite(transformedLength) ? transformed / transformedLength : float3(0.0);
        }
        """

    /// `fabricHash(v)`, a PCG hash, and `fabricUnit(v)`, a hash as a float in [0, 1). Integer, so
    /// every index of a long stream gets its own value, where Lygia's float hashes repeat past 2²⁴.
    static let hashHelpers = """
    uint fabricHash(uint v) {
        const uint state = v * 747796405u + 2891336453u;
        const uint word = ((state >> ((state >> 28u) + 4u)) ^ state) * 277803737u;
        return (word >> 22u) ^ word;
    }

    float fabricUnit(uint v) {
        return float(v >> 8) * (1.0 / 16777216.0);
    }
    """

    /// Lygia's `path`, such as `generative/curl.msl`, with its includes inlined, from the copy
    /// Fabric ships; nil when it can't be read. Kernels take noise from here, as Fabric's image
    /// generators do, so a field means the same thing wherever it is sampled.
    static func lygiaSource(_ path: String) -> String?
    {
        guard let url = Bundle.module.resourceURL?.appending(path: "lygia").appending(path: path) else { return nil }
        return try? MetalFileCompiler(watch: false).parse(url)
    }

    /// `expression`, a `float4` uniform, as a value of `elementType`'s Metal type.
    static func constant(_ expression: String, as elementType: PortType) -> String
    {
        switch elementType
        {
        case .Int: return "int((\(expression)).x)"
        case .Vector2: return "(\(expression)).xy"
        case .Vector3: return "(\(expression)).xyz"
        case .Vector4: return "(\(expression))"
        default: return "(\(expression)).x"
        }
    }

    /// The value `port` holds, as the `float4` a uniform carries: a scalar in x, a vector from x.
    static func uniformVector(from port: Port?) -> simd_float4
    {
        switch port?.snapshotValue()
        {
        case .Float(let value): return simd_float4(value, 0, 0, 0)
        case .Int(let value): return simd_float4(Float(value), 0, 0, 0)
        case .Vector2(let value): return simd_float4(value.x, value.y, 0, 0)
        case .Vector3(let value): return simd_float4(value, 0)
        case .Vector4(let value): return value
        case .Quaternion(let value): return value.vector
        default: return .zero
        }
    }
}
