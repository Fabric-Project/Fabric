//
//  StreamScanMode.swift
//  Fabric
//

import Foundation

/// Which running sum Stream Scan gives.
public enum StreamScanMode: String, CaseIterable
{
    case inclusive = "Inclusive"
    case exclusive = "Exclusive"
}
