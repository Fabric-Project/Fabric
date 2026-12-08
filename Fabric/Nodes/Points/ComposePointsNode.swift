//
//  ComposePointsNode.swift
//  Fabric
//

import Foundation
import Satin
import Metal
import SwiftUI
import simd

/// Builds published Points from streams without copying: each attribute is a stream's own buffer.
public final class ComposePointsNode: Node
{
    override public class var name: String { "Points Compose" }
    override public class var nodeType: Node.NodeType { .Points }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String { "Builds points from streams without copying them: positions, and the normals, colors, sizes, texture coordinates, scales, rotations, stroke starts and custom attributes its settings add. Inverse of Points Decompose. Every stream must have the same count; an unwired attribute is left out. Turn arrays into streams with Stream from Array. Draw the points with Geometry Compose. Track Motion gives each point last frame's position by index, for velocity and motion blur; for points whose order changes, such as packed particles, wire Previous Positions instead." }

    override public class func registerPorts(context: Context) -> [(name: String, port: Port)]
    {
        super.registerPorts(context: context) + [
            ("inputPositions", NodePort<GPUStream<simd_float3>>(name: "Positions", kind: .Inlet, description: "One position per point")),
            ("outputPoints", NodePort<Satin.Points>(name: "Points", kind: .Outlet, description: "The published points")),
        ]
    }

    public var inputPositions: NodePort<GPUStream<simd_float3>> { port(named: "inputPositions") }
    public var outputPoints: NodePort<Satin.Points> { port(named: "outputPoints") }

    private static let normalsPortName = "inputNormals"
    private static let colorsPortName = "inputColors"
    private static let sizesPortName = "inputSizes"
    private static let texcoordsPortName = "inputTexcoords"
    private static let scalesPortName = "inputScales"
    private static let rotationsPortName = "inputRotations"
    private static let strokeStartsPortName = "inputStrokeStarts"
    private static let previousPositionsPortName = "inputPreviousPositions"
    private static let customPortPrefix = "inputCustom."

    // MARK: Settings

    private(set) var pointsSettings: PointsSettings
    /// Set by a settings change, so the next execute publishes even with unchanged inputs.
    private var settingsChanged = true
    private var executionStatus: NodeStatus?

    public required init(context: Context)
    {
        self.pointsSettings = .positionsOnly
        super.init(context: context)
    }

    public init(context: Context, settings: PointsSettings)
    {
        self.pointsSettings = settings.normalized()
        super.init(context: context)
        rebuildAttributePorts()
    }

    public required init(from decoder: any Decoder) throws
    {
        self.pointsSettings = ((try? PointsSettings(from: decoder)) ?? .positionsOnly).normalized()
        try super.init(from: decoder)
        rebuildAttributePorts()
    }

    override public var settings: (any NodeSettings)? { pointsSettings }

    override public func apply(_ settings: any NodeSettings)
    {
        guard let settings = settings as? PointsSettings else { return }
        pointsSettings = settings.normalized()
        rebuildAttributePorts()
        settingsChanged = true
        performOnMainAsync { [weak self] in self?._settingsModelStorage?.refreshFromNode() }
        super.apply(settings)
    }

    /// Adds the inputs the settings ask for and removes the rest, keeping each surviving port,
    /// then orders them: Positions, the standard attributes, custom attributes, output.
    private func rebuildAttributePorts()
    {
        let settings = pointsSettings
        var wanted: [(name: String, displayName: String, portType: PortType, description: String)] = []
        if settings.hasNormals { wanted.append((Self.normalsPortName, "Normals", .Stream(elementType: .Vector3), "One normal per point")) }
        if settings.hasColors { wanted.append((Self.colorsPortName, "Colors", .Stream(elementType: .Vector4), "One color per point")) }
        if settings.hasSizes { wanted.append((Self.sizesPortName, "Sizes", .Stream(elementType: .Float), "One size per point, multiplying a material's point size")) }
        if settings.hasTexcoords { wanted.append((Self.texcoordsPortName, "Texture Coordinates", .Stream(elementType: .Vector2), "One texture coordinate per point")) }
        if settings.hasScales { wanted.append((Self.scalesPortName, "Scales", .Stream(elementType: .Vector3), "One scale per point, along each axis")) }
        if settings.hasRotations { wanted.append((Self.rotationsPortName, "Rotations", .Stream(elementType: .Vector4), "One orientation per point, a unit quaternion x y z w")) }
        if settings.hasStrokeStarts { wanted.append((Self.strokeStartsPortName, "Stroke Starts", .Stream(elementType: .Bool), "True at each stroke's first point, where Points to Line Geometry breaks the line")) }
        if settings.hasPreviousPositions
        {
            wanted.append((Self.previousPositionsPortName, "Previous Positions", .Stream(elementType: .Vector3),
                           "Where each point was last frame, for velocity and motion blur. Unwired, Track Motion matches last frame's positions by index"))
        }
        for attribute in settings.customAttributes
        {
            wanted.append((attribute.portName(prefix: Self.customPortPrefix), attribute.name, .Stream(elementType: attribute.streamElementType),
                           "One \(attribute.name) per point"))
        }

        let wantedNames = Set(wanted.map({ $0.name }))
        let dynamicNames = [Self.normalsPortName, Self.colorsPortName, Self.sizesPortName, Self.texcoordsPortName,
                            Self.scalesPortName, Self.rotationsPortName, Self.previousPositionsPortName, Self.strokeStartsPortName]
        for port in ports
        {
            guard let registryName = registryKey(of: port),
                  dynamicNames.contains(registryName) || registryName.hasPrefix(Self.customPortPrefix)
            else { continue }
            if !wantedNames.contains(registryName) { removePort(port) }
        }

        // A kept port of another type, such as one saved before its type changed, is retyped on its id.
        for port in wanted
        {
            addOrReplaceDynamicPortPreservingIdentity(name: port.name, displayName: port.displayName, portType: port.portType,
                                                      kind: .Inlet, description: port.description)
        }

        let order = ["inputPositions"] + wanted.map({ $0.name }) + ["outputPoints"]
        let ordered: [Port] = order.compactMap { name in let port: Port? = findPort(named: name); return port }
        if ordered.count == ports.count { reorderPorts(ordered) }
    }

    // MARK: Status

    override public func deriveStatuses() -> [NodeStatus]
    {
        executionStatus.map { [$0] } ?? []
    }

    private func setExecutionStatus(_ status: NodeStatus?)
    {
        guard status != executionStatus else { return }
        executionStatus = status
        invalidatePresentation()
    }

    private enum AssemblyProblem: Error
    {
        case partialStream
        case countsDiffer(String)

        var message: String
        {
            switch self
            {
            case .partialStream: return "Positions covers only part of its buffer; Points can't draw part of a stream yet"
            case .countsDiffer(let name): return "\(name) has a different count from Positions"
            }
        }
    }

    // MARK: Execute

    override public func execute(renderer: GraphRenderer,
                                 executionInfo: GraphExecutionInfo,
                                 renderPassDescriptor: MTLRenderPassDescriptor,
                                 commandBuffer: MTLCommandBuffer) throws
    {
        let path = executionInfo.iterationInfo?.iterationPath ?? []
        guard settingsChanged || ports.contains(where: { $0.kind == .Inlet && $0.valueDidChange }) || unsettledPaths.contains(path) else { return }
        settingsChanged = false

        guard let positions = inputPositions.value, positions.count.capacity > 0 else
        {
            forgetMotion(at: path)
            setExecutionStatus(nil)
            outputPoints.send(nil)
            return
        }

        do
        {
            outputPoints.send(try makePoints(positions: positions, path: path, commandBuffer: commandBuffer))
            setExecutionStatus(nil)
        }
        catch let problem as AssemblyProblem
        {
            setExecutionStatus(.error(problem.message))
            outputPoints.send(nil)
        }
        catch let problem as AttributeNameError
        {
            setExecutionStatus(.error(problem.localizedDescription))
            outputPoints.send(nil)
        }
        catch let problem as PointsError
        {
            setExecutionStatus(.error("These streams can't make points: \(problem)"))
            outputPoints.send(nil)
        }
        catch
        {
            throw FabricError(.execution(.failed), severity: .recoverable, message: "Points could not be published: \(error)")
        }
    }

    private func makePoints(positions: GPUStream<simd_float3>, path: [Int], commandBuffer: MTLCommandBuffer) throws -> Satin.Points
    {
        // Points count every element of the position attribute; a shorter view needs a count it lacks.
        let count = positions.count
        if case .known(let known) = count, known != positions.attribute.count { throw AssemblyProblem.partialStream }

        let settings = pointsSettings
        var attributes: [(AttributeName, PublishedAttribute)] = [(.position, positions.attribute)]
        if settings.hasNormals
        {
            try appendAttribute(.normal, portName: Self.normalsPortName, displayName: "Normals", as: simd_float3.self, count: count, to: &attributes)
        }
        if settings.hasColors
        {
            try appendAttribute(.color, portName: Self.colorsPortName, displayName: "Colors", as: simd_float4.self, count: count, to: &attributes)
        }
        if settings.hasSizes
        {
            try appendAttribute(.size, portName: Self.sizesPortName, displayName: "Sizes", as: Float.self, count: count, to: &attributes)
        }
        if settings.hasTexcoords
        {
            try appendAttribute(.texcoord, portName: Self.texcoordsPortName, displayName: "Texture Coordinates", as: simd_float2.self, count: count, to: &attributes)
        }
        if settings.hasScales
        {
            try appendAttribute(.scale, portName: Self.scalesPortName, displayName: "Scales", as: simd_float3.self, count: count, to: &attributes)
        }
        if settings.hasRotations
        {
            try appendAttribute(.rotation, portName: Self.rotationsPortName, displayName: "Rotations", as: simd_float4.self, count: count, to: &attributes)
        }
        if settings.hasStrokeStarts
        {
            try appendAttribute(.strokeStart, portName: Self.strokeStartsPortName, displayName: "Stroke Starts", as: Bool.self, count: count, to: &attributes)
        }
        try appendPreviousPositions(positions: positions, path: path, commandBuffer: commandBuffer, to: &attributes)
        for custom in settings.customAttributes
        {
            let portName = custom.portName(prefix: Self.customPortPrefix)
            switch custom.components
            {
            case 1: try appendAttribute(.custom(custom.name), portName: portName, displayName: custom.name, as: Float.self, count: count, to: &attributes)
            case 2: try appendAttribute(.custom(custom.name), portName: portName, displayName: custom.name, as: simd_float2.self, count: count, to: &attributes)
            case 3: try appendAttribute(.custom(custom.name), portName: portName, displayName: custom.name, as: simd_float3.self, count: count, to: &attributes)
            default: try appendAttribute(.custom(custom.name), portName: portName, displayName: custom.name, as: simd_float4.self, count: count, to: &attributes)
            }
        }

        switch count
        {
        case .known:
            return try Satin.Points(attributes: attributes, bounds: nil)
        case let .gpu(arguments, _):
            return try Satin.Points(attributes: attributes, bounds: nil, drawArguments: arguments)
        }
    }

    /// Adds the stream wired to `portName`, if any. It must carry the same count as Positions: the
    /// same number, or the same GPU count reference.
    private func appendAttribute<Element: GPUStreamElement>(_ key: AttributeName,
                                                            portName: String,
                                                            displayName: String,
                                                            as _: Element.Type,
                                                            count: GPUStreamCount,
                                                            to attributes: inout [(AttributeName, PublishedAttribute)]) throws
    {
        guard let stream = (findPort(named: portName) as NodePort<GPUStream<Element>>?)?.value else { return }
        guard stream.count == count else { throw AssemblyProblem.countsDiffer(displayName) }
        attributes.append((key, stream.attribute))
    }

    // MARK: Motion

    /// Last frame's positions for each Iterator iteration (or [] outside one), which Track Motion
    /// gives as each point's previous position.
    private var lastPositions: [[Int]: AnyGPUStream] = [:]
    /// Iterations whose published points still give a previous position other than the current
    /// one: they run once more, though nothing changed, so still points stop moving.
    private var unsettledPaths = Set<[Int]>()
    private let motionKernel = ComputeKernel()
    private lazy var motionPlaceholder: MTLBuffer? = context.device.makeBuffer(length: 16, options: .storageModeShared)
    private var motionLayoutScratch = ContiguousArray<StreamKernel.Layout>()

    /// Runs once more after its positions stop changing, so the points it published last stop moving.
    override public var isDirty: Bool { super.isDirty || !unsettledPaths.isEmpty }

    override public func enableExecution(renderer: GraphRenderer) throws
    {
        motionKernel.compile(source: Self.motionKernelSource, functionNames: ["pointsTrackMotion"], device: context.device)
        try super.enableExecution(renderer: renderer)
    }

    override public func disableExecution(renderer: GraphRenderer) throws
    {
        motionKernel.release()
        lastPositions.removeAll()
        unsettledPaths.removeAll()
        try super.disableExecution(renderer: renderer)
    }

    private func forgetMotion(at path: [Int])
    {
        lastPositions.removeValue(forKey: path)
        unsettledPaths.remove(path)
    }

    /// Previous Positions when wired; else, with Track Motion, last frame's positions by index.
    private func appendPreviousPositions(positions: GPUStream<simd_float3>, path: [Int], commandBuffer: MTLCommandBuffer,
                                         to attributes: inout [(AttributeName, PublishedAttribute)]) throws
    {
        let settings = pointsSettings
        if settings.hasPreviousPositions,
           let wired = (findPort(named: Self.previousPositionsPortName) as NodePort<GPUStream<simd_float3>>?)?.value
        {
            forgetMotion(at: path)
            guard wired.count == positions.count else { throw AssemblyProblem.countsDiffer("Previous Positions") }
            attributes.append((.previousPosition, wired.attribute))
            return
        }
        guard settings.tracksMotion else
        {
            forgetMotion(at: path)
            return
        }

        let previous = try trackedPrevious(for: positions, path: path, commandBuffer: commandBuffer)
        lastPositions[path] = positions.anyStream
        if previous === positions.attribute { unsettledPaths.remove(path) } else { unsettledPaths.insert(path) }
        attributes.append((.previousPosition, previous))
    }

    /// Where each point was when this iteration last ran: the same index of last frame's positions.
    /// A point past last frame's count is new, so it comes from where it is. With nothing to
    /// compare, or the same positions, it's the positions themselves: no motion.
    private func trackedPrevious(for positions: GPUStream<simd_float3>, path: [Int], commandBuffer: MTLCommandBuffer) throws -> PublishedAttribute
    {
        guard let last = lastPositions[path], last.attribute !== positions.attribute else { return positions.attribute }

        // Last frame's buffer as it is, when it covers every point and every point it covers was live.
        if case .known = last.count, case .known = positions.count, last.attribute.count >= positions.attribute.count
        {
            return last.attribute
        }

        // Otherwise, merged on the GPU: last frame's live points, then this frame's beyond them.
        guard let pipeline = motionKernel.pipelines?.first, let placeholder = motionPlaceholder else { return positions.attribute }
        let capacity = positions.attribute.count
        let buffer = try context.gpuAllocator.makeBuffer(length: max(capacity, 1) * 16, memoryClass: .gpuOnly, label: "Points Previous Positions")
        guard let encoder = commandBuffer.makeComputeCommandEncoder() else
        {
            throw FabricError(.execution(.gpu), severity: .recoverable, message: "Unable to encode Points motion")
        }
        var length = UInt32(capacity)
        encoder.label = "Points Motion"
        encoder.setBytes(&length, length: 4, index: 0)
        encoder.setBuffer(buffer, offset: 0, index: 1)
        StreamKernel.bind(streams: [last, positions.anyStream], encoder: encoder, firstBuffer: 2, placeholder: placeholder,
                          layouts: &motionLayoutScratch)
        BaseGPUPointsNode.dispatchPerPoint(encoder, pipeline: pipeline, count: capacity)
        encoder.endEncoding()
        return PublishedAttribute(adopting: buffer, layout: AttributeLayout(scalar: .float32, components: 3, byteOffset: 0, byteStride: 16),
                                  count: capacity)
    }

    private static let motionFields = [StreamKernelField(name: "last", elementType: .Vector3),
                                       StreamKernelField(name: "current", elementType: .Vector3)]

    private static let motionKernelSource = """
    #include <metal_stdlib>
    using namespace metal;

    \(StreamKernel.preamble)

    \(StreamKernel.inputsStruct(named: "PointsMotionInputs", fields: motionFields))

    kernel void pointsTrackMotion(constant uint &capacity [[buffer(0)]],
        device float4 *previous [[buffer(1)]],
    \(StreamKernel.inputParameters(motionFields, firstBuffer: 2))
        uint id [[thread_position_in_grid]]) {
    \(StreamKernel.inputsInitializer(structName: "PointsMotionInputs", fields: motionFields))
        if (id >= capacity) { return; }
        previous[id] = float4(id < inputs.last.count() ? inputs.last.read(id) : inputs.current.read(id), 1.0);
    }
    """

    // MARK: Settings View

    /// Nil until a settings view asks for it.
    private var _settingsModelStorage: NodeSettingsModel<PointsSettings>?

    var settingsModel: NodeSettingsModel<PointsSettings>
    {
        performOnMainSync
        {
            if let model = _settingsModelStorage { return model }
            let model = NodeSettingsModel(node: self, settings: pointsSettings)
            _settingsModelStorage = model
            return model
        }
    }

    override public func providesSettingsView() -> Bool { true }

    override public func settingsView() -> AnyView
    {
        performOnMainSync
        {
            AnyView(PointsSettingsForm(settings: Bindable(settingsModel).settings,
                                       caption: "Positions are always an input. Turn on the other per-point streams these points carry.",
                                       showsMotion: true))
        }
    }

    override public var settingsSize: SettingsViewSize { .Medium }
}
