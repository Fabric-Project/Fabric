//
//  BaseGeometryNode.swift
//  Fabric
//
//  Created by Anton Marini on 10/3/25.
//

import Foundation
import Satin
import simd
import Metal

/// Base implementation for geometry providers, including the standard Primitive
/// input, Geometry output, and publication lifecycle.
///
/// External plug-ins can subclass this type, provide ``geometry``, and override
/// ``execute(renderer:executionInfo:renderPassDescriptor:commandBuffer:)`` when
/// they need specialized geometry work.
open class BaseGeometryNode : Node
{
    override open class var name:String { "Geometry" }
    override open class var nodeType:Node.NodeType { .Geometery }
    override open class var nodeExecutionMode: Node.ExecutionMode { .Provider }
    override open class var nodeTimeMode: Node.TimeMode { .None }
    override open class var nodeDescription: String { "Provides \(Self.name)"}

    override open class func registerPorts(context: Context) -> [(name: String, port: Port)] {
        let ports = super.registerPorts(context: context)
        
        return ports +
        [
            ("inputPrimitiveType", ParameterPort(parameter:StringParameter("Primitive", "Triangle", ["Point", "Line", "Line Strip", "Triangle", "Triangle Strip"], .dropdown, "Rendering primitive type for the geometry mesh")) ),
            ("outputGeometry",  NodePort<Geometry>(name: "Geometry", kind: .Outlet, description: "The generated geometry mesh")),
        ]
    }
    
    public var inputPrimitiveType: NodePort<String>   { port(named: "inputPrimitiveType") }
    public var outputGeometry: NodePort<Geometry>   { port(named: "outputGeometry") }

    open var geometry: Geometry {
        fatalError("Subclasses must override geometry")
    }
            
    public func evaluate(geometry:Geometry, atTime:TimeInterval) -> Bool
    {
        var shouldOutput = false
        
        if self.inputPrimitiveType.valueDidChange
        {
            geometry.primitiveType = self.primitiveType()
            shouldOutput = true
        }
        
        // We use this for disconnect / reconnect logic...
        // Maybe this needs to go into a super call? :X 
        if self.isDirty
        {
            shouldOutput = true
        }
        
        return shouldOutput
    }
    
    override open func execute(renderer:GraphRenderer, executionInfo:GraphExecutionInfo, renderPassDescriptor: MTLRenderPassDescriptor, commandBuffer: MTLCommandBuffer) throws
    {
        let shouldOutput = self.evaluate(geometry: self.geometry, atTime: executionInfo.timing.time)

        if shouldOutput
        {
            // The same geometry goes out each time; its content revision tells the inlets whether it
            // changed. A geometry built lazily, as shapes are, is built now rather than at its first
            // draw, so its revision already counts what our parameters just changed.
            self.geometry.prepareVertexData()
            self.outputGeometry.send(self.geometry)
        }
    }
    
    /// Resolves the standard Primitive input to its Metal primitive type.
    public func primitiveType() -> MTLPrimitiveType
    {
        switch self.inputPrimitiveType.value
        {
        case "Point":
            return .point
            
        case "Line":
            return .line

        case "Line Strip":
            return .lineStrip
            
        case "Triangle":
            return .triangle
            
        case "Triangle Strip":
            return .triangleStrip

        default: return .triangle
        }
    }
}
