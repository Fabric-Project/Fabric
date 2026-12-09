//
//  StreamOperandSettings.swift
//  Fabric
//

import Foundation

/// The settings of a node with Value-or-Stream operands: its element type, as the strategy, and
/// each operand's source by its key. These change the ports; the operation and toggles are
/// parameters, as they don't.
public struct StreamOperandSettings: StrategySettings
{
    public var strategy: String
    public var sources: [String: StreamOperandSource]

    public init(strategy: String, sources: [String: StreamOperandSource])
    {
        self.strategy = strategy
        self.sources = sources
    }
}
