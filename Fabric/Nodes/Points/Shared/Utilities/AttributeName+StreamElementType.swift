//
//  AttributeName+StreamElementType.swift
//  Fabric
//

import Foundation
import Satin

extension AttributeName
{
    /// The stream a canonical attribute is read as or written from, from its declared type
    /// (`canonicalType`): Bool for one uint8, else Float to Vector 4 by its float components. A
    /// rotation, a unit quaternion x y z w, is a Vector 4 stream, so any Vector 4 stream connects.
    /// Nil for one no stream carries, and for custom names, which declare their own components.
    var streamElementType: PortType?
    {
        guard let type = canonicalType, let scalar = type.scalars.first else { return nil }
        switch (scalar, type.components)
        {
        case (.uint8, 1): return .Bool
        case (.float32, 1): return .Float
        case (.float32, 2): return .Vector2
        case (.float32, 3): return .Vector3
        case (.float32, 4): return .Vector4
        default: return nil
        }
    }
}
