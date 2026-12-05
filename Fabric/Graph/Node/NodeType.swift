//
//  NodeType.swift
//  Fabric
//
//  Created by Anton Marini on 6/21/25.
//

import Foundation
import SwiftUI
import Satin

extension Node
{
    // Only really used in the UI
    public enum NodeTypeGroups: String, CaseIterable
    {
        case All
        case SceneGraph // Renderer, Object, Camera, Light, Mesh
        case Mesh
        case Image // Texture / Shader
        case Parameter
        case Utility
        case Plugin

        func nodeTypes() -> [Node.NodeType]
        {
            switch self
            {
            case .All: return Node.NodeType.allCases
            case .SceneGraph: return Node.NodeType.ObjectType.nodeTypes() + [.Subgraph]
            case .Mesh: return [.Geometery, .Points, .Streams, .Material]
            case .Image: return Node.NodeType.ImageType.nodeTypes()
            case .Parameter: return Node.NodeType.ParameterType.nodeTypes()
            case .Utility: return [Node.NodeType.Utility]
            case .Plugin: return []
            }
        }

        func imageName() -> String
        {
            switch self
            {
            case .All: return "circle.dotted.circle"
            case .SceneGraph: return "globe"
            case .Mesh: return "cube"
            case .Image: return "camera.filters"
            case .Parameter: return "beziercurve"
            case .Utility: return "gear"
            case .Plugin: return "puzzlepiece.extension"
            }
        }

        func image() -> Image
        {
            return SwiftUI.Image(systemName: imageName())
        }
    }
    
    public enum NodeType : CustomStringConvertible, CaseIterable, Equatable, Hashable
    {
        public enum ParameterType : String, CaseIterable, Equatable, Hashable
        {
            case Numeric // This is for Nodes that can handle any numeric type
            case Boolean
            case Number
            case Vector
            case Quaternion
            case Transform
            case Color

            // Non Numeric
            case String
            case Array
            case Dictionary
            case IO

            static func nodeTypes() -> [Node.NodeType] {
                return Self.allCases.map{ Node.NodeType.Parameter(parameterType:$0) }
            }
        }
        
        // Inspired by CIFilter Categories, but uh, different!
        public enum ImageType : String, CaseIterable, Equatable, Hashable
        {
            case BaseEffect
            case Loader
            case Generator
            case ShapeGenerator
            case ShapeOperator
            case ColorAdjust
            case ColorEffect
            case ColorSpace
            case ColorToneMap
            case Film
            case Lens
            case Composite
            case Mix
            case Mixers
            case Tile
            case Blur
            case Descimate
            case Distort
            case Geometry
            case Morphology
            case Mask
            case Analysis

            static func nodeTypes() -> [Node.NodeType] {
                return Self.allCases.map{ Node.NodeType.Image(imageType:$0) }
            }
        }
        
        // Anything renderable in a Satin scene graph
        public enum ObjectType:String, CaseIterable, Equatable, Hashable
        {
            case Camera
            case Light
            case Mesh // Renderable ?
            case Loader
//            case Scene
            static func nodeTypes() -> [Node.NodeType] {
                return Self.allCases.map{ Node.NodeType.Object(objectType:$0) }
            }
        }
        
        case Renderer // Renders a scene graph
        case Subgraph
        case Object(objectType:ObjectType) // Scene graph, owns transforms
        case Points
        /// Typed GPU arrays: making, computing, converting and reading back streams.
        case Streams
        case Geometery
        case Material
        case Image(imageType:ImageType)
        case Parameter(parameterType:ParameterType)
        case Utility

        public static var allCases: [Node.NodeType] { return
            [.Renderer ]
            + ObjectType.nodeTypes()
            + [ .Subgraph, .Geometery, .Points, .Streams, .Material, ]
            + ImageType.nodeTypes()
            + ParameterType.nodeTypes()
            + [ .Utility ]
        }
        
        public var description: String
        {
            switch self
            {
            case .Subgraph: return "Sub Graph"
            case .Renderer: return "Renderer"
            case .Object(let objectType): return objectType.rawValue
            case .Points: return "Points"
            case .Streams: return "Streams"
            case .Geometery: return "Geometery"
            case .Material: return "Material"
            case .Image(imageType: let imageType): return "Image \(imageType.rawValue.titleCase)"
            case .Parameter(let paramType): return "\(paramType.rawValue) Parameter"
            case .Utility: return "Utility"
            }
        }
        
        public func color() -> Color
        {
//            return [Color.red, .blue, .green, .yellow, .orange, .pink, .purple, .gray].randomElement( ) ?? .gray
           
            switch self
            {
            case .Image:
                return Color.nodeTexture

            case .Points:
                return Color.nodePoints

            case .Streams:
                return Color.nodeStream
                
            case .Geometery:
                return Color.nodeGeometry

            case .Object(let objectType):
                
                    switch objectType
                    {
                    case .Camera:
                        return Color.nodeCamera
                        
                    case .Light:
                        return Color.nodeObject
                        
                    case .Mesh:
                        return Color.nodeMesh
                        
                    case .Loader:
                        return Color.nodeMesh
//
//                    case .Scene:
//                        return Color.nodeObject
                    }
                
            
            case .Material:
                return Color.nodeMaterial

            case .Subgraph:
                return Color.nodeRender
           
            case .Renderer:
                return Color.nodeRender

            case .Parameter(_):
                return Color(hue: 0, saturation: 0, brightness: 0.9)
        
            case .Utility:
                return Color(hue: 0, saturation: 0, brightness: 0.9)
            }
            
        }
        
        public func secondaryColor() -> Color
        {
            switch self
            {
            case .Parameter, .Utility:
                return self.color( ).opacity(0.6)
                
            default:
                return self.color()
            }
        }
        
        public func backgroundColor() -> Color
        {
            return self.color().opacity(0.6)
        }
        
        
        public func imageName() -> String
        {
            switch self
            {
            case .Image:
                return "photo"

            case .Points:
                return "aqi.medium"

            case .Streams:
                return "water.waves"
                
            case .Geometery:
                return "squareshape.split.3x3"

            case .Object(let objectType):
                
                    switch objectType
                    {
                    case .Camera:
                        return "video"
                        
                    case .Light:
                        return "lightbulb"
                        
                    case .Mesh:
                        return "cube.transparent"
                        
                    case .Loader:
                        return "document"
//
//                    case .Scene:
//                        return Color.nodeObject
                    }
                
            
            case .Material:
                return "scribble.variable"

            case .Subgraph:
                return "capsule.on.rectangle"
           
            case .Renderer:
                return "sparkles.tv"

            case .Parameter(let parmeterType):
                switch parmeterType
                {
                case .Numeric:
                    return "function"
                case .Boolean:
                    return "circle.lefthalf.filled"
                case .Number:
                    return "number"
                case .Vector:
                    return "line.diagonal"
                case .Quaternion:
                    return "rotate.3d"
                case .Transform:
                    return "move.3d"
                case .Color:
                    return "paintpalette"

                case .String:
                    return "textformat.characters"
                case .Array:
                    return "square.grid.3x3"
                case .Dictionary:
                    return "square.2.layers.3d.top.filled"
                case .IO:
                    return "cable.coaxial"
                    
                default:
                    return "button.programmable"
                }
                        
            case .Utility:
                return "gear"
            }
            
        }
        
        func image() -> Image
        {
            return SwiftUI.Image(systemName: imageName())
        }
    }
}
