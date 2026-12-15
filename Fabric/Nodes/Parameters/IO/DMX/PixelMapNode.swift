//
//  PixelMapNode.swift
//  Fabric
//
//  Pixel mapping: samples an image where each light sits (a line for an LED
//  strip or bar, a grid for a matrix) and outputs their DMX channels, so the
//  lights follow the visuals. Feed Channels into DMX Output.
//

import Foundation
import Satin
import simd
import Metal
import SwiftUI

public final class PixelMapNode: Node, NodeExecutionPolicy
{
    override public class var name: String { "Pixel Map" }
    override public class var nodeType: Node.NodeType { .Parameter(parameterType: .IO) }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String {
        "Samples an image where each light sits and outputs their DMX channels (0–1) for DMX Output. Line: Pixel Count lights from Start to End (an LED strip or pixel bar). Grid: Columns × Rows over the whole frame (an LED matrix), in the order it's wired. Color Order matches the fixture (RGB, GRB for many LED strips, RGBW, or Dimmer for single-channel lights). Gamma makes LED brightness look right. Preview shows each sample point filled with the colour its light gets."
    }

    /// Mirrors PixelMapUniforms in PixelMap.metal, field for field.
    private struct PixelMapUniforms
    {
        var textureTransform: simd_float4x4
        var imageSize: SIMD2<UInt32>
        var pointCount: UInt32
        var sampleRadius: Int32
        var markerRadius: Int32
    }

    override public class func registerPorts() -> [(name: String, port: Port)]
    {
        let ports: [(name: String, port: Port)] =
        [
            ("inputImage", NodePort<FabricImage>(name: "Image", kind: .Inlet, description: "The visuals the lights should follow")),
            ("inputLayout", ParameterPort(parameter: StringParameter("Layout", PixelMapLayout.Shape.line.rawValue, PixelMapLayout.Shape.allCases.map(\.rawValue), .dropdown, "Line: lights along a line (strip, bar). Grid: a matrix over the whole frame"))),
            ("inputPixelCount", ParameterPort(parameter: IntParameter("Pixel Count", 30, 1, PixelMapLayout.maximumPoints, .inputfield, "Line: number of lights"))),
            ("inputStartX", ParameterPort(parameter: FloatParameter("Start X", 0.0, 0.0, 1.0, .slider, "Line: first light, across the frame (0 = left)"))),
            ("inputStartY", ParameterPort(parameter: FloatParameter("Start Y", 0.5, 0.0, 1.0, .slider, "Line: first light, down the frame (0 = top)"))),
            ("inputEndX", ParameterPort(parameter: FloatParameter("End X", 1.0, 0.0, 1.0, .slider, "Line: last light, across"))),
            ("inputEndY", ParameterPort(parameter: FloatParameter("End Y", 0.5, 0.0, 1.0, .slider, "Line: last light, down"))),
            ("inputColumns", ParameterPort(parameter: IntParameter("Columns", 16, 1, 1024, .inputfield, "Grid: lights across"))),
            ("inputRows", ParameterPort(parameter: IntParameter("Rows", 8, 1, 1024, .inputfield, "Grid: lights down"))),
            ("inputWiring", ParameterPort(parameter: StringParameter("Wiring", PixelMapLayout.Wiring.rows.rawValue, PixelMapLayout.Wiring.allCases.map(\.rawValue), .dropdown, "Grid: the order the lights are chained. Snake = every other row (or column) runs backwards, as most LED matrices are wired"))),
            ("inputColorOrder", ParameterPort(parameter: StringParameter("Color Order", PixelColorOrder.rgb.rawValue, PixelColorOrder.allCases.map(\.rawValue), .dropdown, "Channels per light, in the fixture's order. Many LED strips are GRB; Dimmer = one brightness channel"))),
            ("inputBrightness", ParameterPort(parameter: FloatParameter("Brightness", 1.0, 0.0, 1.0, .slider, "Master level for all lights"))),
            ("inputGamma", ParameterPort(parameter: FloatParameter("Gamma", 2.2, 1.0, 4.0, .slider, "LEDs look too bright in the darks without correction; 2.2 matches the screen. 1 = off"))),
            ("inputSampleSize", ParameterPort(parameter: IntParameter("Sample Size", 2, 0, 16, .inputfield, "Averages this many pixels around each point (0 = one pixel). Larger = smoother, less flicker"))),
            ("inputPreview", ParameterPort(parameter: BoolParameter("Preview", true, .toggle, "Draw the sample points on the Preview output"))),
            ("outputChannels", NodePort<ContiguousArray<Float>>(name: "Channels", kind: .Outlet, description: "DMX channels (0–1), light after light in wiring order: DMX Output's Channels")),
            ("outputPixelCount", NodePort<Int>(name: "Pixel Count", kind: .Outlet, description: "Number of lights")),
            ("outputPreview", NodePort<FabricImage>(name: "Preview", kind: .Outlet, description: "The image with every sample point marked")),
        ]
        return super.registerPorts() + ports
    }

    public var inputImage: NodePort<FabricImage>                 { port(named: "inputImage") }
    public var inputLayout: ParameterPort<String>                { port(named: "inputLayout") }
    public var inputPixelCount: ParameterPort<Int>               { port(named: "inputPixelCount") }
    public var inputStartX: ParameterPort<Float>                 { port(named: "inputStartX") }
    public var inputStartY: ParameterPort<Float>                 { port(named: "inputStartY") }
    public var inputEndX: ParameterPort<Float>                   { port(named: "inputEndX") }
    public var inputEndY: ParameterPort<Float>                   { port(named: "inputEndY") }
    public var inputColumns: ParameterPort<Int>                  { port(named: "inputColumns") }
    public var inputRows: ParameterPort<Int>                     { port(named: "inputRows") }
    public var inputWiring: ParameterPort<String>                { port(named: "inputWiring") }
    public var inputColorOrder: ParameterPort<String>            { port(named: "inputColorOrder") }
    public var inputBrightness: ParameterPort<Float>             { port(named: "inputBrightness") }
    public var inputGamma: ParameterPort<Float>                  { port(named: "inputGamma") }
    public var inputSampleSize: ParameterPort<Int>               { port(named: "inputSampleSize") }
    public var inputPreview: ParameterPort<Bool>                 { port(named: "inputPreview") }
    public var outputChannels: NodePort<ContiguousArray<Float>>  { port(named: "outputChannels") }
    public var outputPixelCount: NodePort<Int>                   { port(named: "outputPixelCount") }
    public var outputPreview: NodePort<FabricImage>              { port(named: "outputPreview") }

    // MARK: - Settings (Execution Policy)

    /// Asynchronous by default: lights are live output, so rendering shouldn't
    /// wait on the GPU for them. Synchronous gives frame-exact channels.
    static let defaultSettings = ExecutionPolicySettings(executionPolicy: .asynchronous)

    private var policySettings: ExecutionPolicySettings
    {
        didSet { performOnMainAsync { [weak self] in self?.settingsModelStorage?.refreshFromNode() } }
    }

    public var executionPolicy: ExecutionPolicy
    {
        get { self.policySettings.executionPolicy }
        set { setSettings(ExecutionPolicySettings(executionPolicy: newValue)) }
    }

    public required init(context: Context)
    {
        self.policySettings = Self.defaultSettings
        super.init(context: context)
    }

    public init(context: Context, settings: ExecutionPolicySettings)
    {
        self.policySettings = settings
        super.init(context: context)
    }

    public required init(from decoder: any Decoder) throws
    {
        self.policySettings = (try? ExecutionPolicySettings(from: decoder)) ?? Self.defaultSettings
        try super.init(from: decoder)
    }

    override public var settings: (any NodeSettings)? { self.policySettings }

    override public func apply(_ settings: any NodeSettings)
    {
        guard let settings = settings as? ExecutionPolicySettings else { return }
        self.policySettings = settings
        super.apply(settings)
    }

    private var settingsModelStorage: NodeSettingsModel<ExecutionPolicySettings>?

    private var settingsModel: NodeSettingsModel<ExecutionPolicySettings>
    {
        performOnMainSync
        {
            if let model = self.settingsModelStorage { return model }
            let model = NodeSettingsModel(node: self, settings: self.policySettings)
            self.settingsModelStorage = model
            return model
        }
    }

    override public func providesSettingsView() -> Bool { true }

    override public func settingsView() -> AnyView
    {
        performOnMainSync { AnyView(ExecutionPolicySettingsView(model: self.settingsModel, caption: "Synchronous waits for the GPU so the channels match this frame exactly (best for exports). Asynchronous keeps rendering and sends the colours a frame later (best for live shows).")) }
    }

    override public var settingsSize: SettingsViewSize { .Small }

    // MARK: - State

    private var pipelines: [String: MTLComputePipelineState] = [:]
    private var currentLayout: PixelMapLayout? = nil
    private var pointBuffer: MTLBuffer? = nil
    private var colorBuffer: MTLBuffer? = nil
    private var pointCount = 0
    private let readbackGate = PixelMapReadbackGate()
    private var previousDeliveryMode: ExecutionPolicy? = nil
    private var channels = ContiguousArray<Float>()   // reused frame to frame

    /// PixelMap.metal, compiled once per device and shared by every Pixel Map.
    private static let libraryCache = PixelMapLibraryCache()

    override public func stopExecution(renderer: GraphRenderer) throws
    {
        self.previousDeliveryMode = nil
        self.readbackGate.end()
        try super.stopExecution(renderer: renderer)
    }

    // MARK: - Execute

    override public func execute(renderer: GraphRenderer,
                                 executionInfo: GraphExecutionInfo,
                                 renderPassDescriptor: MTLRenderPassDescriptor,
                                 commandBuffer: MTLCommandBuffer)
    throws
    {
        let deliveryMode = self.executionPolicy
        if self.previousDeliveryMode != deliveryMode
        {
            self.cancelPendingCompletions()
            self.readbackGate.end()
            self.previousDeliveryMode = deliveryMode
        }

        let anyInputChanged = self.ports.contains { $0.kind == .Inlet && $0.valueDidChange }
        guard anyInputChanged, let image = self.inputImage.value else { return }

        try self.updatePointsIfNeeded(device: self.context.device)
        guard let pointBuffer = self.pointBuffer, let colorBuffer = self.colorBuffer, self.pointCount > 0 else { return }

        // Async: one readback in flight at a time (the colour buffer is reused).
        if deliveryMode == .asynchronous && self.readbackGate.isBusy { return }

        let texture = image.texture
        let showsPreview = self.inputPreview.value ?? true
        let markerRadius = Int32(max(2, min(texture.width, texture.height) / 200))
        var uniforms = PixelMapUniforms(textureTransform: image.textureTransform,
                                        imageSize: SIMD2(UInt32(texture.width), UInt32(texture.height)),
                                        pointCount: UInt32(self.pointCount),
                                        sampleRadius: Int32(min(max(self.inputSampleSize.value ?? 2, 0), 16)),
                                        markerRadius: markerRadius)

        let previewImage: FabricImage? = try (showsPreview
            ? renderer.newImage(withWidth: texture.width, height: texture.height, format: .rgba16Float)
            : nil)

        guard let encoder = commandBuffer.makeComputeCommandEncoder() else { return }
        encoder.label = "Pixel Map"
        do
        {
            encoder.setComputePipelineState(try self.pipeline(named: "pixelMapSample"))
            encoder.setTexture(texture, index: 0)
            encoder.setBytes(&uniforms, length: MemoryLayout<PixelMapUniforms>.stride, index: 0)
            encoder.setBuffer(pointBuffer, offset: 0, index: 1)
            encoder.setBuffer(colorBuffer, offset: 0, index: 2)
            encoder.dispatchThreads(MTLSize(width: self.pointCount, height: 1, depth: 1),
                                    threadsPerThreadgroup: MTLSize(width: 64, height: 1, depth: 1))

            if let previewImage
            {
                encoder.setComputePipelineState(try self.pipeline(named: "pixelMapCopy"))
                encoder.setTexture(texture, index: 0)
                encoder.setTexture(previewImage.texture, index: 1)
                encoder.dispatchThreads(MTLSize(width: texture.width, height: texture.height, depth: 1),
                                        threadsPerThreadgroup: MTLSize(width: 16, height: 16, depth: 1))

                encoder.memoryBarrier(scope: [.textures, .buffers])
                let markerSide = Int(2 * markerRadius + 1)
                encoder.setComputePipelineState(try self.pipeline(named: "pixelMapMarkers"))
                encoder.setTexture(previewImage.texture, index: 0)
                encoder.setBytes(&uniforms, length: MemoryLayout<PixelMapUniforms>.stride, index: 0)
                encoder.setBuffer(pointBuffer, offset: 0, index: 1)
                encoder.setBuffer(colorBuffer, offset: 0, index: 2)
                encoder.dispatchThreads(MTLSize(width: self.pointCount, height: markerSide * markerSide, depth: 1),
                                        threadsPerThreadgroup: MTLSize(width: 8, height: 8, depth: 1))
            }
        }
        catch
        {
            encoder.endEncoding()
            throw error
        }
        encoder.endEncoding()

        if let previewImage
        {
            previewImage.textureTransform = image.textureTransform
            self.outputPreview.send(previewImage)
        }

        // Settings captured now; the colours may arrive a frame later.
        let pointCount = self.pointCount
        let colorOrder = PixelColorOrder(rawValue: self.inputColorOrder.value ?? "") ?? .rgb
        let brightness = min(max(self.inputBrightness.value ?? 1, 0), 1)
        let gamma = max(self.inputGamma.value ?? 2.2, 1)
        let readColors: () -> [simd_float4] = {
            let pointer = colorBuffer.contents().bindMemory(to: simd_float4.self, capacity: pointCount)
            return Array(UnsafeBufferPointer(start: pointer, count: pointCount))
        }
        let deliver: ([simd_float4]) -> Void = { [weak self] colors in
            self?.publish(colors, colorOrder: colorOrder, brightness: brightness, gamma: gamma)
        }

        switch deliveryMode
        {
        case .synchronous:
            try renderer.waitForGPUResults(commandBuffer: commandBuffer)
            deliver(readColors())

        case .asynchronous:
            let gate = self.readbackGate
            gate.begin()
            do
            {
                try commandBuffer.addCompletion(operation: {
                    defer { gate.end() }
                    return readColors()
                }, receive: deliver)
            }
            catch
            {
                gate.end()
                throw error
            }
        }
    }

    // MARK: - Points

    private func updatePointsIfNeeded(device: MTLDevice) throws
    {
        let layout = PixelMapLayout(shape: PixelMapLayout.Shape(rawValue: self.inputLayout.value ?? "") ?? .line,
                                    pixelCount: self.inputPixelCount.value ?? 30,
                                    start: simd_float2(self.inputStartX.value ?? 0, self.inputStartY.value ?? 0.5),
                                    end: simd_float2(self.inputEndX.value ?? 1, self.inputEndY.value ?? 0.5),
                                    columns: self.inputColumns.value ?? 16,
                                    rows: self.inputRows.value ?? 8,
                                    wiring: PixelMapLayout.Wiring(rawValue: self.inputWiring.value ?? "") ?? .rows)
        guard layout != self.currentLayout else { return }

        // A readback may still be using the old colour buffer.
        self.cancelPendingCompletions()
        self.readbackGate.end()

        let points = layout.points()
        guard let pointBuffer = device.makeBuffer(bytes: points, length: MemoryLayout<simd_float2>.stride * points.count, options: .storageModeShared),
              let colorBuffer = device.makeBuffer(length: MemoryLayout<simd_float4>.stride * points.count, options: .storageModeShared)
        else
        {
            throw FabricError(.execution(.gpu), severity: .recoverable, message: "Pixel Map: could not allocate point buffers")
        }
        self.pointBuffer = pointBuffer
        self.colorBuffer = colorBuffer
        self.pointCount = points.count
        self.currentLayout = layout
        self.outputPixelCount.send(points.count)
    }

    // MARK: - Publishing (execution owner)

    private func publish(_ colors: [simd_float4], colorOrder: PixelColorOrder, brightness: Float, gamma: Float)
    {
        self.channels.removeAll(keepingCapacity: true)
        for color in colors
        {
            let clamped = simd_clamp(simd_float3(color.x, color.y, color.z), simd_float3(repeating: 0), simd_float3(repeating: 1))
            let corrected = simd_float3(pow(clamped.x, gamma), pow(clamped.y, gamma), pow(clamped.z, gamma)) * brightness
            colorOrder.append(corrected, to: &self.channels)
        }
        self.outputChannels.send(self.channels)
    }

    // MARK: - Shaders

    private func pipeline(named kernelName: String) throws -> MTLComputePipelineState
    {
        if let pipeline = self.pipelines[kernelName] { return pipeline }
        let device = self.context.device
        guard let library = try Self.library(for: device),
              let function = library.makeFunction(name: kernelName)
        else
        {
            throw FabricError(.execution(.gpu), severity: .recoverable, message: "Pixel Map: Metal kernel '\(kernelName)' not found")
        }
        let pipeline = try device.makeComputePipelineState(function: function)
        self.pipelines[kernelName] = pipeline
        return pipeline
    }

    private static func library(for device: MTLDevice) throws -> MTLLibrary?
    {
        try Self.libraryCache.library(for: device)
    }
}

/// One readback in flight at a time; a request abandoned for over a second
/// stops blocking new ones.
final class PixelMapReadbackGate: @unchecked Sendable
{
    private let lock = NSLock()
    private var startTime: Date? = nil

    var isBusy: Bool
    {
        self.lock.withLock
        {
            guard let startTime = self.startTime else { return false }
            return Date().timeIntervalSince(startTime) < 1
        }
    }

    func begin() { self.lock.withLock { self.startTime = Date() } }
    func end()   { self.lock.withLock { self.startTime = nil } }
}

/// Compiles PixelMap.metal from the package's Compute resources once per device.
final class PixelMapLibraryCache: @unchecked Sendable
{
    private let lock = NSLock()
    private var libraries: [ObjectIdentifier: MTLLibrary] = [:]

    func library(for device: MTLDevice) throws -> MTLLibrary?
    {
        try self.lock.withLock
        {
            let key = ObjectIdentifier(device)
            if let library = self.libraries[key] { return library }
            guard let url = Bundle.module.url(forResource: "PixelMap", withExtension: "metal", subdirectory: "Compute") else { return nil }
            let library = try device.makeLibrary(source: String(contentsOf: url, encoding: .utf8), options: nil)
            self.libraries[key] = library
            return library
        }
    }
}
