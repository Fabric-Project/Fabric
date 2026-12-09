//
//  PointsSettings.swift
//  Fabric
//

import Foundation
import Satin

/// Which per-point streams Points Compose takes and Points Decompose gives. Positions are always there.
public struct PointsSettings: NodeSettings
{
    public var hasNormals: Bool
    public var hasColors: Bool
    public var hasSizes: Bool
    public var hasTexcoords: Bool
    /// Per-point scale along each axis (canonical `scale`), as splats and instances carry.
    public var hasScales: Bool
    /// Per-point orientation as a quaternion (canonical `rotation`), as splats and instances carry.
    public var hasRotations: Bool
    /// In order: they take the custom slots in this order.
    public var customAttributes: [PointsCustomAttribute]
    /// Gives each point where it was last frame, for velocity and motion blur: last frame's
    /// positions, matched by index, unless Previous Positions is wired.
    public var tracksMotion: Bool
    /// Adds a Previous Positions input, for points whose indices don't stay put from frame to
    /// frame, such as particles Stream Compact packs: carry each one's previous position alongside it.
    public var hasPreviousPositions: Bool
    /// Where strokes start (canonical `strokeStart`), one Bool per point, true at each stroke's first:
    /// Points to Line Geometry breaks the line there.
    public var hasStrokeStarts: Bool

    public init(hasNormals: Bool, hasColors: Bool, hasSizes: Bool, hasTexcoords: Bool, hasScales: Bool, hasRotations: Bool,
                customAttributes: [PointsCustomAttribute], tracksMotion: Bool = true, hasPreviousPositions: Bool = false,
                hasStrokeStarts: Bool = false)
    {
        self.hasNormals = hasNormals
        self.hasColors = hasColors
        self.hasSizes = hasSizes
        self.hasTexcoords = hasTexcoords
        self.hasScales = hasScales
        self.hasRotations = hasRotations
        self.customAttributes = customAttributes
        self.tracksMotion = tracksMotion
        self.hasPreviousPositions = hasPreviousPositions
        self.hasStrokeStarts = hasStrokeStarts
    }

    // Saved before motion tracking existed: tracked, with no Previous Positions input.
    public init(from decoder: any Decoder) throws
    {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.hasNormals = try container.decode(Bool.self, forKey: .hasNormals)
        self.hasColors = try container.decode(Bool.self, forKey: .hasColors)
        self.hasSizes = try container.decode(Bool.self, forKey: .hasSizes)
        self.hasTexcoords = try container.decode(Bool.self, forKey: .hasTexcoords)
        self.hasScales = try container.decodeIfPresent(Bool.self, forKey: .hasScales) ?? false
        self.hasRotations = try container.decodeIfPresent(Bool.self, forKey: .hasRotations) ?? false
        self.customAttributes = try container.decode([PointsCustomAttribute].self, forKey: .customAttributes)
        self.tracksMotion = try container.decodeIfPresent(Bool.self, forKey: .tracksMotion) ?? true
        self.hasPreviousPositions = try container.decodeIfPresent(Bool.self, forKey: .hasPreviousPositions) ?? false
        self.hasStrokeStarts = try container.decodeIfPresent(Bool.self, forKey: .hasStrokeStarts) ?? false
    }

    /// Positions only, tracking motion.
    public static let positionsOnly = PointsSettings(hasNormals: false,
                                                     hasColors: false,
                                                     hasSizes: false,
                                                     hasTexcoords: false,
                                                     hasScales: false,
                                                     hasRotations: false,
                                                     customAttributes: [],
                                                     tracksMotion: true,
                                                     hasPreviousPositions: false,
                                                     hasStrokeStarts: false)

    /// The same settings with custom attributes Points can take (see `PointsCustomAttribute.normalized`).
    func normalized() -> PointsSettings
    {
        var result = self
        result.customAttributes = PointsCustomAttribute.normalized(customAttributes, requiringIdentifiers: false)
        return result
    }
}
