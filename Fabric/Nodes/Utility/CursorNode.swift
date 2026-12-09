//
//  CursorNode.swift
//  Fabric
//
//  Created by Anton Marini on 10/15/25.
//

import Foundation
import Satin
import Metal
import simd

#if os(macOS)
import AppKit
#else
import SwiftUI
#endif

public class CursorNode : Node
{
    override public class var name:String { "Cursor" }
    override public class var nodeType:Node.NodeType { Node.NodeType.Parameter(parameterType: .IO) }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Provider }

    // Execution mode value is used to determine when this node is evaluated
    override public class var nodeTimeMode: Node.TimeMode { .None }

    // User interface description
    override public class var nodeDescription: String { "Provides Cursor (Mouse or Touch) Position and Button / Tap state" }

    // Ports
    public let outputCursorPosition:NodePort<simd_float2>
    public let outputCursorPositionInFabricUnits:NodePort<simd_float2>
    public let outputTap:NodePort<Bool>
    public override var ports: [Port] { [self.outputCursorPosition, self.outputCursorPositionInFabricUnits, self.outputTap] + super.ports }
      
    public required init(context: Context)
    {
        self.outputCursorPosition = NodePort<simd_float2>(name: "Pixels", kind: .Outlet, description: "Current cursor position in pixels")
        self.outputCursorPositionInFabricUnits = NodePort<simd_float2>(
            name: "Units",
            kind: .Outlet,
            description: "Current cursor position in Fabric units (-1...1 horizontally, aspect-scaled vertically)"
        )
        self.outputTap = NodePort<Bool>(name: "Tap" , kind: .Outlet, description: "True when mouse button is pressed")
        
        super.init(context: context)
    }
    
    enum CodingKeys : String, CodingKey
    {
        case outputCursorPositionPort
        case outputCursorPositionInFabricUnitsPort
        case outputTapPort
    }

    override public func encode(to encoder:Encoder) throws
    {
        var container = encoder.container(keyedBy: CodingKeys.self)
        
        try container.encode(self.outputCursorPosition, forKey: .outputCursorPositionPort)
        try container.encode(self.outputCursorPositionInFabricUnits, forKey: .outputCursorPositionInFabricUnitsPort)
        try container.encode(self.outputTap, forKey: .outputTapPort)

        try super.encode(to: encoder)
    }
    
    public required init(from decoder: any Decoder) throws
    {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        self.outputCursorPosition =  try container.decode(NodePort<simd_float2>.self, forKey: .outputCursorPositionPort)
        self.outputCursorPositionInFabricUnits = try container.decodeIfPresent(
            NodePort<simd_float2>.self,
            forKey: .outputCursorPositionInFabricUnitsPort
        ) ?? NodePort<simd_float2>(
            name: "Units",
            kind: .Outlet,
            description: "Current cursor position in Fabric units (-1...1 horizontally, aspect-scaled vertically)"
        )
        self.outputTap = try container.decode(NodePort<Bool>.self, forKey: .outputTapPort)

        try super.init(from: decoder)
    }

    static func fabricUnitPosition(
        from pixelPosition: simd_float2,
        renderSize: (width: Float, height: Float)
    ) -> simd_float2
    {
        guard renderSize.width > 0, renderSize.height > 0 else { return .zero }

        let aspect = renderSize.height / renderSize.width
        return simd_float2(
            remap(pixelPosition.x, 0, renderSize.width, -1, 1),
            remap(pixelPosition.y, 0, renderSize.height, -aspect, aspect)
        )
    }

#if os(macOS)
    /// Pixels in what the renderer draws. A place in the output view is taken as a fraction of the
    /// view, since the render size need not be the view's size times its backing scale: a fixed
    /// resolution, or a subgraph's own renderer, differ from it. Without the view, the window's
    /// place scaled to pixels.
    static func pixelPosition(of point: simd_float2,
                              viewSize: simd_float2?,
                              renderSize: (width: Float, height: Float),
                              scaleFactor: Float) -> simd_float2
    {
        guard let viewSize, viewSize.x > 0, viewSize.y > 0 else { return point * scaleFactor }
        return point / viewSize * simd_float2(renderSize.width, renderSize.height)
    }

    private func publishCursorPosition(_ point: CGPoint, viewSize: simd_float2?, renderer: GraphRenderer)
    {
        let pixelPosition = Self.pixelPosition(of: simd_float2(Float(point.x), Float(point.y)),
                                               viewSize: viewSize,
                                               renderSize: renderer.renderEncoder.size,
                                               scaleFactor: renderer.resizeScaleFactor)
        self.outputCursorPosition.send(pixelPosition)
        self.outputCursorPositionInFabricUnits.send(Self.fabricUnitPosition(
            from: pixelPosition,
            renderSize: renderer.renderEncoder.size
        ))
    }
#endif
    
#if os(macOS)
    private let moveEventTypesWeListenFor:[NSEvent.EventType] = [
        .mouseMoved
        ]
    
    private let downEventTypesWeListenFor:[NSEvent.EventType] = [
        .leftMouseDown,
        .rightMouseDown,
        .otherMouseDown,
        .leftMouseDragged,
        .rightMouseDragged,
        .otherMouseDragged
        
        ]
    
    private let upEventTypesWeListenFor:[NSEvent.EventType] = [
        .leftMouseUp,
        .rightMouseUp,
        .otherMouseUp,
        ]

    private var eventTypesWeListenFor:[NSEvent.EventType] {
        moveEventTypesWeListenFor + downEventTypesWeListenFor + upEventTypesWeListenFor
    }
#endif
    
    
    override public func execute(renderer:GraphRenderer,
                                 executionInfo:GraphExecutionInfo,
                                 renderPassDescriptor: MTLRenderPassDescriptor,
                                 commandBuffer: MTLCommandBuffer)
    throws
    {
        
#if os(macOS)
        if let event = executionInfo.eventInfo?.event
        {
            // In the output view's own coordinates where the renderer placed the event; the window's otherwise.
            let point = executionInfo.eventInfo?.location.map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) } ?? event.locationInWindow
            let viewSize = executionInfo.eventInfo?.location == nil ? nil : executionInfo.eventInfo?.viewSize

            if moveEventTypesWeListenFor.contains(event.type)
            {
                self.publishCursorPosition(point, viewSize: viewSize, renderer: renderer)
            }
            
            if upEventTypesWeListenFor.contains(event.type)
            {
                self.outputTap.send( false )
            }
            else if downEventTypesWeListenFor.contains(event.type)
            {
                self.outputTap.send( true )
             
                self.publishCursorPosition(point, viewSize: viewSize, renderer: renderer)

            }
        }
      
#endif
        
    }
}
