//
//  GeometryPoseTracker.swift
//  Fabric
//

import Foundation
import Satin

/// Notices when a geometry input's pose moves. Transform Pieces poses the same geometry object
/// again when only its transforms change, so a new pose is noticed by its palette's version, not
/// a new input.
struct GeometryPoseTracker
{
    /// The pose last read.
    private var lastPose: (palette: ObjectIdentifier, version: Int)?

    /// Brings `geometry`'s pose up to date and says whether it moved since the last read.
    mutating func poseChanged(_ geometry: Geometry?) -> Bool
    {
        guard let geometry else
        {
            defer { lastPose = nil }
            return lastPose != nil
        }
        // A posed view applies new transforms to its palette when updated.
        geometry.update()
        let pose = geometry.jointPalette.map { (palette: ObjectIdentifier($0), version: $0.poseVersion) }
        defer { lastPose = pose }
        return pose?.palette != lastPose?.palette || pose?.version != lastPose?.version
    }
}
