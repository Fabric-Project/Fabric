//
//  StreamListSettings.swift
//  Fabric
//

import Foundation
import Metal
import Satin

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
