//
//  StreamDistanceMatrixSettings.swift
//  Fabric
//

import Foundation

/// The settings of a Stream Distance Matrix: the element type, as the strategy, and the most pairs
/// it measures.
public struct StreamDistanceMatrixSettings: StrategySettings
{
    public var strategy: String
    public var maximumPairs: Int

    public init(strategy: String, maximumPairs: Int)
    {
        self.strategy = strategy
        self.maximumPairs = maximumPairs
    }
}
