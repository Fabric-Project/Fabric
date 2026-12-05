//
//  StreamOperandSource.swift
//  Fabric
//

import Foundation

/// Where an operand comes from: one value for every element, or a stream.
public enum StreamOperandSource: String, CaseIterable, Codable, Sendable
{
    case value = "Value"
    case stream = "Stream"
}
