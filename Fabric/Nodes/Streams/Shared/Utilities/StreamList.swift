//
//  StreamList.swift
//  Fabric
//

import Foundation
import Metal
import Satin

/// What a stream-list node shares: its streams' ports, their output storage, and the GPU count it writes.
enum StreamList
{
    /// The outputs, resolved when the settings change.
    static func resolveOutputs(of node: Node, streams: [StreamKernelField], label: String) -> [StreamKernel.ResolvedOutput]
    {
        StreamKernel.resolveOutputs(of: node, fields: streams, labelPrefix: label)
    }

    /// The ports with `prefix` for `streams`, in order.
    static func resolve(of node: Node, prefix: String, streams: [StreamKernelField]) -> [(any GPUStreamPort)?]
    {
        streams.map { field in
            let port: Port? = node.findPort(named: prefix + field.name + "." + field.elementTypeName)
            return port as? any GPUStreamPort
        }
    }

    /// `device <type> *<prefix><name> [[buffer(n)]],` for each stream from `firstBuffer`.
    static func outputParameters(_ streams: [StreamKernelField], prefix: String, firstBuffer: Int) -> String
    {
        streams.enumerated().map { index, field in
            "    device \(StreamKernel.outputStorage(field.elementType).bufferType) *\(prefix)\(field.name) [[buffer(\(firstBuffer + index))]],"
        }.joined(separator: "\n")
    }

    /// `streams` renamed `<prefix><name>`, for inputs a kernel reads under names of its own.
    static func renamed(_ streams: [StreamKernelField], prefix: String) -> [StreamKernelField]
    {
        streams.map { StreamKernelField(name: prefix + $0.name, elementType: $0.elementType) }
    }

    /// Writes one `MTLDrawPrimitivesIndirectArguments` record: `count` vertices, one instance. A GPU
    /// stream count is this record's vertex count.
    static let writeCountHelper = """
    inline void fabricWriteCount(device uint *arguments, uint count) {
        arguments[0] = count;
        arguments[1] = 1;
        arguments[2] = 0;
        arguments[3] = 0;
    }
    """

    /// A buffer for one GPU-written count record.
    static func makeCountBuffer(allocator: GPUAllocator, label: String) throws -> MTLBuffer
    {
        try allocator.makeBuffer(length: PointsDrawArguments.recordLength, memoryClass: .gpuOnly, label: label)
    }
}
