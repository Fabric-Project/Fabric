//
//  MeshNode.swift
//  Fabric
//
//  Created by Anton Marini on 4/26/25.
//

import Foundation
import Satin
import simd
import Metal

public class InstancedMeshNode : BaseRenderableNode<InstancedMesh>
{
    override public class var name:String { "Instanced Mesh" }
    override public class var nodeType:Node.NodeType  { Node.NodeType.Object(objectType: .Mesh) }
    override public class var nodeDescription: String { "Draws one copy of the Geometry and Material per transform in Transforms, a stream, made on the GPU with no readback: build it with Stream Transform Compose, Stream Compute, or Stream from Array from an array of transforms. A count the GPU wrote draws only that many copies. Its bounds are then unknown, so it is never culled."}

    // Ports
    override public class func registerPorts(context: Context) -> [(name: String, port: Port)] {
        let ports = super.registerPorts(context: context)
        
        return [
            ("inputGeometry", NodePort<Geometry>(name: "Geometry", kind: .Inlet, description: "Geometry mesh to render")),
            ("inputMaterial", NodePort<Material>(name: "Material", kind: .Inlet, description: "Material to apply to the geometry")),
            ("inputTransforms", NodePort<GPUStream<simd_float4x4>>(name: "Transforms", kind: .Inlet, description: "One transform per instance")),
            ("inputCastsShadow", ParameterPort(parameter:BoolParameter("Enable Shadows", true, .button, "When enabled, the mesh casts and receives shadows"))),
            ("inputDoubleSided", ParameterPort(parameter:BoolParameter("Double Sided", false, .button, "When enabled, renders both front and back faces"))),
            ("inputCullingMode", ParameterPort(parameter:StringParameter("Culling Mode", "Back", ["Back", "Front", "None"], .dropdown, "Which faces to cull during rendering"))),
        ] + ports
    }
    // Proxy Ports
    public var inputGeometry:NodePort<Geometry> { port(named: "inputGeometry") }
    public var inputMaterial:NodePort<Material> { port(named: "inputMaterial") }
    public var inputTransforms:NodePort<GPUStream<simd_float4x4>> { port(named: "inputTransforms") }
    public var inputCastsShadow:ParameterPort<Bool> { port(named: "inputCastsShadow") }
    public var inputDoubleSided:ParameterPort<Bool> { port(named: "inputDoubleSided") }
    public var inputCullingMode:ParameterPort<String> { port(named: "inputCullingMode") }
  
    override public var object:InstancedMesh? { 
        // This is tricky - we want to output nil if we have no inputGeometry  / inputMaterial from upstream ports
        if let _ = self.inputGeometry.value ,
           let _ = self.inputMaterial.value
        {
            return mesh
        }
        
        return nil
    }
    
    private let instanceTransforms = ComputeKernel()
    /// Set when the instance kernel compiles or a mesh is made, so the next execution gives the
    /// mesh its transforms even when they haven't changed.
    var transformsNeedApplying = true
    /// Why the last transforms weren't drawn, other than a kernel that didn't compile.
    private var executionStatus: NodeStatus?

    /// Compiles the instance kernel here, never in `execute`.
    override public func enableExecution(renderer: GraphRenderer) throws
    {
        instanceTransforms.compile(source: GPUInstanceTransforms.source, functionNames: GPUInstanceTransforms.functionNames, device: context.device)
        transformsNeedApplying = true
        invalidatePresentation()
        try super.enableExecution(renderer: renderer)
    }

    override public func disableExecution(renderer: GraphRenderer) throws
    {
        instanceTransforms.release()
        try super.disableExecution(renderer: renderer)
    }

    override public func deriveStatuses() -> [NodeStatus]
    {
        super.deriveStatuses() + [instanceTransforms.failure.map { NodeStatus.error($0) }, executionStatus].compactMap { $0 }
    }

    private func setExecutionStatus(_ status: NodeStatus?)
    {
        guard status != executionStatus else { return }
        executionStatus = status
        invalidatePresentation()
    }

    private var mesh: InstancedMesh? = nil
    {
        didSet
        {
            // Relying on side effects - this triggers
            self.graph?.syncNodesToScene(removingObject: oldValue)
        }
    }

    override public func teardown()
    {
        super.teardown()
        self.mesh = nil
    }
    
    override public func evaluate(object: Object?, atTime: TimeInterval) -> Bool
    {
        var shouldOutput = super.evaluate(object: object, atTime: atTime)
        
        // If subclass has object that isnt a mesh, but its own scene graph..
        // We need to handle that in the parent :(
        guard let mesh = object as? Mesh else { return shouldOutput }
        
        if self.inputCastsShadow.valueDidChange,
           let castShadow = self.inputCastsShadow.value,
           let receiveShadow = self.inputCastsShadow.value
        {
            mesh.castShadow = castShadow
            mesh.receiveShadow = receiveShadow
            shouldOutput = true
        }
        
        if self.inputCullingMode.valueDidChange
        {
            mesh.cullMode = self.cullMode()
            shouldOutput = true
        }

        if self.inputDoubleSided.valueDidChange
        {
            mesh.doubleSided = self.inputDoubleSided.value ?? false
            shouldOutput = true
        }
        
        return shouldOutput
    }
    
    override public func execute(renderer:GraphRenderer,
                                 executionInfo:GraphExecutionInfo,
                                 renderPassDescriptor: MTLRenderPassDescriptor,
                                 commandBuffer: MTLCommandBuffer)
    throws
    {
        if (self.inputGeometry.valueDidChange
            || self.inputMaterial.valueDidChange)
        {
            if let geometery = self.inputGeometry.value,
               let material = self.inputMaterial.value
            {
                if let mesh = mesh
                {
                    let geometryJustAttached = mesh.geometry !== geometery
                    let materialJustAttached = mesh.material !== material

                    if geometryJustAttached
                    {
                        let windingOrder = mesh.windingOrder
                        mesh.geometry = geometery
                        mesh.windingOrder = windingOrder
                    }

                    if materialJustAttached
                    {
                        mesh.material = material
                    }

                    self.applyCurrentMeshState(mesh)
                }
                else
                {
                    let mesh = InstancedMesh(context:self.context, geometry: geometery, material: material, count: 0)
                    self.applyCurrentMeshState(mesh)

                    self.mesh = mesh
                    transformsNeedApplying = true
                }
            }
            else
            {
                mesh = nil
            }
        }
            
        if let mesh = mesh
        {
            let _ = self.evaluate(object: mesh, atTime: executionInfo.timing.time)
            
            if self.inputTransforms.valueDidChange || transformsNeedApplying
            {
                transformsNeedApplying = false
                applyTransforms(to: mesh)
            }
        }
     }

    /// Gives `mesh` one instance per transform in the stream, drawn up to its count, a GPU-written
    /// one included; no stream, or no compiled kernel, draws none.
    func applyTransforms(to mesh: InstancedMesh, coordinateTransform: simd_float4x4 = matrix_identity_float4x4)
    {
        guard let transforms = inputTransforms.value,
              let compiled = instanceTransforms.pipelines,
              let pipelines = GPUInstanceTransforms.Pipelines(compiled)
        else
        {
            setExecutionStatus(nil)
            mesh.setInstanceMatrices([])
            return
        }
        let liveCount: PointsDrawArguments?
        switch transforms.count
        {
        case .known: liveCount = nil
        case let .gpu(arguments, _): liveCount = arguments
        }
        do
        {
            try mesh.setInstanceTransforms(transforms.attribute, capacity: transforms.count.capacity, liveCount: liveCount, pipelines: pipelines, coordinateTransform: coordinateTransform)
            setExecutionStatus(nil)
        }
        catch
        {
            setExecutionStatus(.error("These transforms can't be drawn: they must be float32, one 4×4 matrix each"))
            mesh.setInstanceMatrices([])
        }
    }

    private func applyCurrentMeshState(_ mesh: InstancedMesh)
    {
        mesh.lookAt(target: simd_float3(repeating: 0))
        mesh.visible = self.inputVisible.value ?? true
        mesh.renderOrder = self.inputRenderOrder.value ?? 0
        // TODO:
        mesh.renderLayer

        mesh.position = self.inputPosition.value ?? .zero
        mesh.scale = self.inputScale.value ?? simd_float3(repeating: 1)

        let orientation = self.inputOrientation.value ?? .zero
        mesh.orientation = simd_quatf(vector: orientation).normalized

        let castShadow = self.inputCastsShadow.value ?? true
        mesh.castShadow = castShadow
        mesh.receiveShadow = castShadow
        mesh.cullMode = self.cullMode()
        mesh.doubleSided = self.inputDoubleSided.value ?? false

    }
    
    internal func cullMode() -> MTLCullMode
    {
        switch self.inputCullingMode.value
        {
        case "Front":
            return .front
        case "Back":
            return .back
            
        default: return .none
        }
    }
}
