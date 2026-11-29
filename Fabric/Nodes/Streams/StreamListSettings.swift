//
//  StreamListSettings.swift
//  Fabric
//

import Foundation
import Metal
import Satin
import SwiftUI

/// The streams a node carries side by side, such as a particle system's position, velocity and age:
/// Stream Emit and Stream Compact treat element `i` of every stream as one particle.
public struct StreamListSettings: NodeSettings
{
    /// Each is a stream inlet and outlet pair, in order. The first is the one counted.
    public var streams: [StreamKernelField]

    public init(streams: [StreamKernelField])
    {
        self.streams = streams
    }

    /// Position, velocity and age: a particle system's usual streams.
    public static let particles = StreamListSettings(streams: [StreamKernelField(name: "position", elementType: .Vector3),
                                                               StreamKernelField(name: "velocity", elementType: .Vector3),
                                                               StreamKernelField(name: "age", elementType: .Float)])

    /// Each stream binds two inputs and an output beside a kernel's own buffers, which fit five of
    /// them within Metal's 31 buffer slots.
    static let maximumStreams = 5

    /// Streams a kernel can declare, at least one.
    func normalized() -> StreamListSettings
    {
        let streams = StreamKernelField.normalized(streams, reserved: [], limit: Self.maximumStreams)
        return StreamListSettings(streams: streams.isEmpty ? Self.particles.streams : streams)
    }

    // A key of its own, so it never meets a key Node saves.
    enum CodingKeys: String, CodingKey
    {
        case streams = "streamList"
    }
}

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

/// Empty streams, one per layout, kept so a node with nothing to write sends the same empty stream
/// each time rather than a new one that would make everything downstream run again.
final class EmptyStreamCache
{
    private var attributes: [String: PublishedAttribute] = [:]

    func send(to output: StreamKernel.ResolvedOutput, placeholder: MTLBuffer) throws
    {
        let key = "\(output.layout.scalar)-\(output.layout.components)-\(output.layout.byteStride)"
        let attribute = attributes[key] ?? PublishedAttribute(adopting: placeholder, layout: output.layout, count: 0)
        attributes[key] = attribute
        try output.port?.sendStream(attribute: attribute, count: .known(0))
    }
}

// MARK: - Settings View

/// The streams in a stream-list node's settings view, applied as they change.
@MainActor
@Observable final class StreamListSettingsModel
{
    var streams: [StreamKernelField]
    {
        didSet
        {
            guard streams != current() else { return }
            apply(StreamListSettings(streams: streams))
        }
    }

    // Constants, so Observation doesn't track them.
    private let current: () -> [StreamKernelField]
    private let apply: (StreamListSettings) -> Void

    init(current: @escaping () -> [StreamKernelField], apply: @escaping (StreamListSettings) -> Void)
    {
        self.current = current
        self.apply = apply
        self.streams = current()
    }

    func refreshFromNode()
    {
        let streams = current()
        if self.streams != streams { self.streams = streams }
    }
}

struct StreamListSettingsView: View
{
    @Bindable var model: StreamListSettingsModel
    let guidance: String

    var body: some View
    {
        VStack(alignment: .leading, spacing: 12)
        {
            Text(guidance)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            StreamKernelFieldsEditor(title: "Streams", fields: $model.streams)
            Text("Up to \(StreamListSettings.maximumStreams) streams. The first is the one counted.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(10)
    }
}
