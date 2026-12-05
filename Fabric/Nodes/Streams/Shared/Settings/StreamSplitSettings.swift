//
//  StreamSplitSettings.swift
//  Fabric
//

import Foundation

let streamSplitMinimumStreamCount = 2
let streamSplitMaximumStreamCount = 16

/// The settings of a Stream Split: the element type, as the strategy, how it shares the elements,
/// and how many streams it makes.
public struct StreamSplitSettings: StrategySettings
{
    public var strategy: String
    public var mode: StreamSplitMode
    public var streamCount: Int

    public init(strategy: String, mode: StreamSplitMode, streamCount: Int)
    {
        self.strategy = strategy
        self.mode = mode
        self.streamCount = streamCount
    }
}
