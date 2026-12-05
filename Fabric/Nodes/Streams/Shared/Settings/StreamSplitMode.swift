//
//  StreamSplitMode.swift
//  Fabric
//

import Foundation

/// How Stream Split shares a stream's elements between its outputs.
public enum StreamSplitMode: String, CaseIterable, Codable, Sendable
{
    /// Block Size elements to each stream in turn, round and round: block-cyclic.
    case roundRobin = "Round Robin"
    /// One equal block per stream, in order.
    case planar = "Planar"
}
