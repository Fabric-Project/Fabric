//
//  MetalFXSpatialUpsample2xNode.swift
//  Fabric
//
//  2x upscales an incoming texture using MetalFX Spatial Upscaling (Metal 3)
//
//  NOTE:
//  - Spatial upscaling is a single-frame effect (no motion/depth needed).
//  - Fabric image processing assumes linear textures internally. See ARCHITECTURE.md.
//
//

import Foundation
import Metal
import MetalFX
import MetalPerformanceShaders
import Satin

final class MetalFXSpatialUpsample2xNode: BaseImageNode
{
    override class var name: String { "Upsample" }
    override class var nodeType: Node.NodeType { .Image(imageType: .Geometry) } // fits Image Processing bucket :contentReference[oaicite:4]{index=4}
    override class var defaultImageInputCountHint: Int? { 1 }
    override class var nodeDescription: String { "Upscales an image 2x using MetalFX spatial upsampling" }

    // MetalFX state
    private var spatialScaler: MTLFXSpatialScaler?
    private var cachedInWidth: Int = 0
    private var cachedInHeight: Int = 0
    private var cachedPixelFormat: MTLPixelFormat = .invalid

    // Output texture cache
//    private var outputTexture: MTLTexture?
    
    override public func execute(renderer:GraphRenderer,
                                 executionInfo:GraphExecutionInfo,
                                 renderPassDescriptor: MTLRenderPassDescriptor,
                                 commandBuffer: MTLCommandBuffer)
    throws
    {
        guard self.imageInputPorts().first?.valueDidChange == true || isDirty else {
            return
        }

        guard let inImage = self.inputImage(at: 0) else {
            return
        }

        let inTex = inImage.texture
        let inputWidth = inTex.width
        let inputHeight = inTex.height
        let inputFormat  = inTex.pixelFormat

        // Rebuild scaler + output texture if the input description changed
        if self.spatialScaler == nil
            || inputWidth != self.cachedInWidth
            || inputHeight != self.cachedInHeight
            || inputFormat != self.cachedPixelFormat
        {
            self.rebuildScalerAndTargets(for: inTex)
        }

        guard let scaler = self.spatialScaler else
        {
            self.outputTexturePort.send(nil)
            return
        }

        let outImage = try renderer.newImage(
            withWidth: inputWidth * 2,
            height: inputHeight * 2,
            format: inputFormat
        )
        outImage.textureTransform = inImage.textureTransform
        // Validate usage (best-effort). MetalFX requires the texture usage be a superset of these.
        // (Some upstream nodes may create textures with too-restrictive usage flags.)
        if !inTex.usage.contains(scaler.colorTextureUsage) {
            // Don’t fatalError in a node graph; just drop output.
            // You can swap to a logger node later.
            self.outputTexturePort.send(nil)
            return
        }

        // Per-frame binding & encode (Apple’s recommended pattern) :contentReference[oaicite:5]{index=5}
        scaler.colorTexture = inTex
        scaler.outputTexture = outImage.texture
        
        // Metal's capture layer sends private messages to the command buffer that an MPSCommandBuffer
        // does not answer, so MetalFX encodes into the Metal command buffer it wraps.
        let metalCommandBuffer = (commandBuffer as? MPSCommandBuffer)?.rootCommandBuffer ?? commandBuffer
        scaler.encode(commandBuffer: metalCommandBuffer)

        self.outputTexturePort.send(outImage)
    }

    private func rebuildScalerAndTargets(for input: MTLTexture)
    {
         let device = self.context.device

        let inputPixelFormat  = input.pixelFormat
        let inputWidth = input.width
        let inputHeight = input.height
        let outputWidth = inputWidth * 2
        let outputHeight = inputHeight * 2

        let desc = MTLFXSpatialScalerDescriptor()
        desc.inputWidth = inputWidth
        desc.inputHeight = inputHeight
        desc.outputWidth = outputWidth
        desc.outputHeight = outputHeight
        desc.colorTextureFormat = inputPixelFormat
        desc.outputTextureFormat = inputPixelFormat

        // Fabric generally treats images as linear internally :contentReference[oaicite:6]{index=6}.
        // Use .linear so MetalFX interprets input/output appropriately.
        desc.colorProcessingMode = .linear

        guard let scaler = desc.makeSpatialScaler(device: device) else {
            self.spatialScaler = nil
            return
        }

        self.spatialScaler = scaler
        self.cachedInWidth = inputWidth
        self.cachedInHeight = inputHeight
        self.cachedPixelFormat = inputPixelFormat
    }
}
