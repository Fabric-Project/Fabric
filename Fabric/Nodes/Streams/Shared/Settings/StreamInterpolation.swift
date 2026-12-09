//
//  StreamInterpolation.swift
//  Fabric
//

import Foundation

/// How Stream Interpolate reads between elements.
public enum StreamInterpolation: String, CaseIterable
{
    /// The closest element.
    case nearest = "Nearest"
    /// The two elements around the position, blended.
    case linear = "Linear"
    /// A smooth curve through every element, from the two on each side (a cardinal spline).
    case cubic = "Cubic"
    /// A smoother curve near, but not through, the elements, from the two on each side.
    case bSpline = "B-Spline"

    var kernelIndex: UInt32 { UInt32(Self.allCases.firstIndex(of: self) ?? 0) }
}
