//
//  CylinderGeometryNode.swift
//  Fabric
//

import Satin
import Foundation
import simd
import Metal

public class CylinderGeometryNode : BaseGeometryNode
{
    public override class var name:String { "Cylinder Geometry" }
    public override class var nodeDescription: String { "Generates a capped cylinder along y, with smooth sides. For flat sides, use Prism Geometry." }

    override public class func registerPorts(context: Context) -> [(name: String, port: Port)] {
        let ports = super.registerPorts(context: context)

        return [
            ("inputRadius", ParameterPort(parameter: FloatParameter("Radius", 1.0, .inputfield, "Radius of the cylinder in world units"))),
            ("inputHeight", ParameterPort(parameter: FloatParameter("Height", 2.0, .inputfield, "Height of the cylinder along y in world units"))),
            ("inputAngularResolution", ParameterPort(parameter: IntParameter("Angular Segments", 60, .inputfield, "Number of segments around the cylinder"))),
            ("inputRadialResolution", ParameterPort(parameter: IntParameter("Radial Segments", 1, .inputfield, "Number of segments from centre to edge on the caps"))),
            ("inputVerticalResolution", ParameterPort(parameter: IntParameter("Vertical Segments", 1, .inputfield, "Number of segments along the height"))),
        ] + ports
    }

    // Proxy Port
    public var inputRadius:ParameterPort<Float> { port(named: "inputRadius") }
    public var inputHeight:ParameterPort<Float> { port(named: "inputHeight") }
    public var inputAngularResolution:ParameterPort<Int> { port(named: "inputAngularResolution") }
    public var inputRadialResolution:ParameterPort<Int> { port(named: "inputRadialResolution") }
    public var inputVerticalResolution:ParameterPort<Int> { port(named: "inputVerticalResolution") }

    public override var geometry: CylinderGeometry { _geometry }
    private lazy var _geometry = CylinderGeometry(context: self.context, radius: 1.0, height: 2.0, angularResolution: 60, radialResolution: 1, verticalResolution: 1)

    override public func evaluate(geometry: Geometry, atTime: TimeInterval) -> Bool
    {
        var shouldOutputGeometry = super.evaluate(geometry: geometry, atTime: atTime)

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

        if self.inputAngularResolution.valueDidChange,
           let inputAngularResolution = self.inputAngularResolution.value
        {
            self.geometry.angularResolution = inputAngularResolution
            shouldOutputGeometry = true
        }

        if self.inputRadialResolution.valueDidChange,
           let inputRadialResolution = self.inputRadialResolution.value
        {
            self.geometry.radialResolution = inputRadialResolution
            shouldOutputGeometry = true
        }

        if self.inputVerticalResolution.valueDidChange,
           let inputVerticalResolution = self.inputVerticalResolution.value
        {
            self.geometry.verticalResolution = inputVerticalResolution
            shouldOutputGeometry = true
        }

        return shouldOutputGeometry
    }
}
