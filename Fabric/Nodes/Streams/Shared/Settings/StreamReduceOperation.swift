//
//  StreamReduceOperation.swift
//  Fabric
//

import Foundation

/// What Stream Reduce makes of a stream.
public enum StreamReduceOperation: String, CaseIterable
{
    case sum = "Sum"
    case minimum = "Minimum"
    case maximum = "Maximum"
    case average = "Average"

    /// The reduction that runs: Average sums, then divides.
    var reduction: StreamReduction.Operation
    {
        switch self
        {
        case .sum, .average: return .sum
        case .minimum: return .minimum
        case .maximum: return .maximum
        }
    }

    var kernelIndex: UInt32 { UInt32(Self.allCases.firstIndex(of: self) ?? 0) }
}
