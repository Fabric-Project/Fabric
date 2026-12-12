//
//  GraphRenderUserInfo.swift
//  Fabric
//
//  Created by Anton Marini on 6/21/25.
//

import Foundation
import Satin
import simd

#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

/// The graph executes at Satin's frame time: one per frame, shared by every execution in it.
public typealias GraphExecutionTiming = FrameTime

public struct GraphEventInfo : Hashable
{
#if os(macOS)
    public var event: NSEvent?
    /// Where a mouse event falls in the output view, in points from its bottom left, as the view
    /// sees it wherever it is hosted. Nil for events with no place, or no view to place them in.
    public var location: simd_float2?
    /// The output view's size in points, which `location` falls within. Nil with `location`.
    public var viewSize: simd_float2?

    public init(event: NSEvent?, location: simd_float2? = nil, viewSize: simd_float2? = nil)
    {
        self.event = event
        self.location = location
        self.viewSize = viewSize
    }
#elseif os(iOS)
    public var event: UIEvent?
    public init(event: UIEvent?)
    {
        self.event = event
    }
#endif
    
    
}

/// If the graph contains iterator information (ie, we expect part of the graph to be evaluated multiple times) this struct is populated
public struct GraphIterationInfo : Hashable
{
    /// the iterator node responsible for this info, should there be more than one
//    public let iteratorNodeID:UUID
    
    /// Total number of iterations expected
    public let totalIterationCount:Int
    /// For the current evaluation, the current iteration index
    public let currentIteration:Int
    /// The enclosing Iterator's info when this Iterator runs inside another; nil for an outermost one.
    public var enclosing:GraphIterationInfo? { enclosingStorage.first }
    /// Holds `enclosing`: a struct can't store itself directly, and an array keeps it Hashable.
    private let enclosingStorage:[GraphIterationInfo]

    public init(totalIterationCount: Int, currentIteration: Int, enclosing: GraphIterationInfo? = nil)
    {
        self.totalIterationCount = totalIterationCount
        self.currentIteration = currentIteration
        self.enclosingStorage = enclosing.map { [$0] } ?? []
    }

    /// Every enclosing Iterator's current iteration, outermost first, then this one's: unique to
    /// this evaluation among all of the frame's, where `currentIteration` alone repeats in each
    /// outer iteration.
    public var iterationPath:[Int] { (enclosing?.iterationPath ?? []) + [currentIteration] }

    public var normalizedCurrentIteration:Float { max(0, Float(self.currentIteration ) / Float(self.totalIterationCount - 1) ) }
}

/// Graph Execution Information that includes metal, timing, node, and custom user info
public class GraphExecutionInfo : Hashable
{
    public static func == (lhs: GraphExecutionInfo, rhs: GraphExecutionInfo) -> Bool
    {
        return lhs.hashValue == rhs.hashValue
    }
    
    public func hash(into hasher: inout Hasher) {
        hasher.combine(self.timing)
        hasher.combine(self.iterationInfo)
        hasher.combine(self.eventInfo)
    }

    /// GraphRenderTiming information specific to the current execution
    public let timing:GraphExecutionTiming

    /// Should part of graph require multuple evaluations for a single execution request, the nodes will have `GraphIterationInfo` available to them
    public var iterationInfo: GraphIterationInfo? = nil

    /// Any events pertinent for the current execution
    public let eventInfo:GraphEventInfo?
    
    public var userInfo: [String: (any Hashable)] = [:]

    /// Exported frames require completed source assets at the requested time.
    public internal(set) var isExporting = false

    public init(timing: GraphExecutionTiming,
                iterationInfo: GraphIterationInfo? = nil,
                eventInfo:GraphEventInfo? = nil,
                userInfo: [String : any Hashable] = [:])
    {
        self.timing = timing
        self.iterationInfo = iterationInfo
        self.userInfo = userInfo
        self.eventInfo = eventInfo
    }
    
    public subscript(key: String) -> Any?
    {
        userInfo[key]
    }
    
    
    
}
