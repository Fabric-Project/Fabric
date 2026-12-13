//
//  SplatTimelinePlayer.swift
//  Fabric
//

import Foundation
import Metal
import Satin
import simd

/// One moment of a 4D scene, as Gaussian Splat Loader sends it.
struct SplatTimelineFrame
{
    /// The splats at that moment, SH included when the scene has it.
    let points: Satin.Points
    let count: Int
    /// The segment the frame came from: Count changes only when it does.
    let segment: AnyObject
}

/// A 4D scene opened for playback, whatever its format: its segments stream through a cache, and
/// the one showing at a time is turned into a frame on the GPU.
protocol SplatTimelinePlayer: AnyObject, Sendable
{
    var duration: Double { get }
    var frameRate: Double { get }
    var frameCount: Int { get }
    var segmentCount: Int { get }
    /// The segment showing at `time` seconds from the start.
    func segmentIndex(at time: Double) -> Int
    /// Starts loading segment `index` in the background, if it isn't in memory.
    func prefetch(_ index: Int)
    func setBudget(_ bytes: Int)
    /// The splats at `time`, written on `commandBuffer`. While the segment showing then isn't in
    /// memory, `.asynchronous` returns nil and `.synchronous` waits for it.
    func frame(at time: Double, policy: Node.ExecutionPolicy, commandBuffer: MTLCommandBuffer, allocator: GPUAllocator) throws -> SplatTimelineFrame?
}

extension SplatTimelinePlayer
{
    /// The frame index showing at `time`, within the scene.
    func frameIndex(at time: Double) -> Int
    {
        min(max(Int((time * frameRate).rounded(.down)), 0), max(frameCount - 1, 0))
    }
}

extension TrigsTimelinePlayer: SplatTimelinePlayer
{
    var segmentCount: Int { file.clips.count }
    func segmentIndex(at time: Double) -> Int { clipIndex(at: time) }
    func prefetch(_ index: Int) { cache.prefetch(index) }
    func setBudget(_ bytes: Int) { cache.setBudget(bytes) }

    func frame(at time: Double, policy: Node.ExecutionPolicy, commandBuffer: MTLCommandBuffer, allocator: GPUAllocator) throws -> SplatTimelineFrame?
    {
        guard let frame = try clipFrame(at: time, policy: policy, commandBuffer: commandBuffer, allocator: allocator) else { return nil }
        return SplatTimelineFrame(points: frame.points, count: frame.segment.count, segment: frame.segment)
    }
}
