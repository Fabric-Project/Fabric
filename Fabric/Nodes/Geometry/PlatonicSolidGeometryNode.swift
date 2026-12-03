//
//  PlatonicSolidGeometryNode.swift
//  Fabric
//

import Satin
import Foundation
import simd
import Metal

/// The five Platonic solids, each corner on a sphere of Radius.
public class PlatonicSolidGeometryNode : BaseGeometryNode
{
    public override class var name:String { "Platonic Solid Geometry" }
    public override class var nodeDescription: String { "Generates a Platonic solid: a tetrahedron, cube, octahedron, dodecahedron or icosahedron, every corner on a sphere of Radius. Flat Faces shades each face flat with its own corners; off, each corner is one vertex, so Geometry Decompose gives one point per corner and Connectivity the solid's faces." }

    public enum Solid: String, CaseIterable
    {
        case tetrahedron = "Tetrahedron"
        case cube = "Cube"
        case octahedron = "Octahedron"
        case dodecahedron = "Dodecahedron"
        case icosahedron = "Icosahedron"

        public var shape: PolyhedronShape
        {
            switch self
            {
            case .tetrahedron: .tetrahedron
            case .cube: .cube
            case .octahedron: .octahedron
            case .dodecahedron: .dodecahedron
            case .icosahedron: .icosahedron
            }
        }
    }

    override public class func registerPorts(context: Context) -> [(name: String, port: Port)] {
        let ports = super.registerPorts(context: context)

        return [
            ("inputShape", ParameterPort(parameter: StringParameter("Shape", Solid.icosahedron.rawValue, Solid.allCases.map(\.rawValue), .dropdown, "Which Platonic solid"))),
            ("inputRadius", ParameterPort(parameter: FloatParameter("Radius", 1.0, .inputfield, "Distance from the centre to every corner in world units"))),
            ("inputFlatFaces", ParameterPort(parameter: BoolParameter("Flat Faces", true, .toggle, "Each face its own corners and normal; off, one vertex per corner with smoothed normals"))),
        ] + ports
    }

    // Proxy Port
    public var inputShape:ParameterPort<String> { port(named: "inputShape") }
    public var inputRadius:ParameterPort<Float> { port(named: "inputRadius") }
    public var inputFlatFaces:ParameterPort<Bool> { port(named: "inputFlatFaces") }

    public override var geometry: PolyhedronGeometry { _geometry }
    private lazy var _geometry = PolyhedronGeometry(context: self.context, shape: Solid.icosahedron.shape)

    override public func evaluate(geometry: Geometry, atTime: TimeInterval) -> Bool
    {
        var shouldOutputGeometry = super.evaluate(geometry: geometry, atTime: atTime)

        if self.inputShape.valueDidChange,
           let solid = self.inputShape.value.flatMap(Solid.init(rawValue:))
        {
            self.geometry.shape = solid.shape
            shouldOutputGeometry = true
        }

        if self.inputRadius.valueDidChange,
           let inputRadius = self.inputRadius.value
        {
            self.geometry.radius = inputRadius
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
