//
//  PrismGeometryNode.swift
//  Fabric
//

import Satin
import Foundation
import simd
import Metal

/// Prisms, antiprisms, pyramids and bipyramids of any number of sides, flat-faced.
public class PrismGeometryNode : BaseGeometryNode
{
    public override class var name:String { "Prism Geometry" }
    public override class var nodeDescription: String { "Generates a flat-faced prism, antiprism, pyramid or bipyramid with 3 to 256 sides: its rings at Radius around y, Height tall. Flat Faces shades each face flat with its own corners; off, each corner is one vertex, so Geometry Decompose gives one point per corner and Connectivity the shape's faces." }

    public enum Kind: String, CaseIterable
    {
        case prism = "Prism"
        case antiprism = "Antiprism"
        case pyramid = "Pyramid"
        case bipyramid = "Bipyramid"

        public func shape(sides: Int) -> PolyhedronShape
        {
            switch self
            {
            case .prism: .prism(sides: sides)
            case .antiprism: .antiprism(sides: sides)
            case .pyramid: .pyramid(sides: sides)
            case .bipyramid: .bipyramid(sides: sides)
            }
        }
    }

    override public class func registerPorts(context: Context) -> [(name: String, port: Port)] {
        let ports = super.registerPorts(context: context)

        return [
            ("inputKind", ParameterPort(parameter: StringParameter("Kind", Kind.prism.rawValue, Kind.allCases.map(\.rawValue), .dropdown, "Prism, antiprism, pyramid or bipyramid"))),
            ("inputSides", ParameterPort(parameter: IntParameter("Sides", 6, PolyhedronShape.sidesRange.lowerBound, PolyhedronShape.sidesRange.upperBound, .inputfield, "Sides of the base, 3 to 256"))),
            ("inputRadius", ParameterPort(parameter: FloatParameter("Radius", 1.0, .inputfield, "Distance from the axis to each ring corner in world units"))),
            ("inputHeight", ParameterPort(parameter: FloatParameter("Height", 2.0, .inputfield, "Height along y in world units"))),
            ("inputFlatFaces", ParameterPort(parameter: BoolParameter("Flat Faces", true, .toggle, "Each face its own corners and normal; off, one vertex per corner with smoothed normals"))),
        ] + ports
    }

    // Proxy Port
    public var inputKind:ParameterPort<String> { port(named: "inputKind") }
    public var inputSides:ParameterPort<Int> { port(named: "inputSides") }
    public var inputRadius:ParameterPort<Float> { port(named: "inputRadius") }
    public var inputHeight:ParameterPort<Float> { port(named: "inputHeight") }
    public var inputFlatFaces:ParameterPort<Bool> { port(named: "inputFlatFaces") }

    public override var geometry: PolyhedronGeometry { _geometry }
    private lazy var _geometry = PolyhedronGeometry(context: self.context, shape: Kind.prism.shape(sides: 6))

    override public func evaluate(geometry: Geometry, atTime: TimeInterval) -> Bool
    {
        var shouldOutputGeometry = super.evaluate(geometry: geometry, atTime: atTime)

        if self.inputKind.valueDidChange || self.inputSides.valueDidChange,
           let kind = self.inputKind.value.flatMap(Kind.init(rawValue:))
        {
            self.geometry.shape = kind.shape(sides: self.inputSides.value ?? 6)
            shouldOutputGeometry = true
        }

        if self.inputRadius.valueDidChange,
           let inputRadius = self.inputRadius.value
        {
            self.geometry.radius = inputRadius
            shouldOutputGeometry = true
        }

        if self.inputHeight.valueDidChange,
           let inputHeight = self.inputHeight.value
        {
            self.geometry.height = inputHeight
            shouldOutputGeometry = true
        }

        if self.inputFlatFaces.valueDidChange,
           let inputFlatFaces = self.inputFlatFaces.value
        {
            self.geometry.flatFaces = inputFlatFaces
            shouldOutputGeometry = true
        }

        return shouldOutputGeometry
    }
}
