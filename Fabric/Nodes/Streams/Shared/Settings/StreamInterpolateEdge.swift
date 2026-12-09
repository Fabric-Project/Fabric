//
//  StreamInterpolateEdge.swift
//  Fabric
//

import Foundation

/// What Stream Interpolate does with a position outside 0 to 1.
public enum StreamInterpolateEdge: String, CaseIterable
{
    case clamp = "Clamp"
    case wrap = "Wrap"

    var kernelIndex: UInt32 { UInt32(Self.allCases.firstIndex(of: self) ?? 0) }
}
