//
//  ComposePointsNode.swift
//  Fabric
//

import Foundation
import Satin
import Metal
import SwiftUI
import simd

// MARK: - Settings

/// A named per-point attribute of one to four floats, beyond the standard ones.
public struct PointsCustomAttribute: Codable, Equatable, Hashable, Sendable
{
    public var name: String
    /// 1 to 4: a Float, Vector 2, Vector 3 or Vector 4 array input.
    public var components: Int

    public init(name: String, components: Int)
    {
        self.name = name
        self.components = components
    }

    /// `attributes` as Points can take them: named, unique, one to four components, no more than
    /// there are custom slots, and, when `requiringIdentifiers`, named as shader identifiers.
    static func normalized(_ attributes: [PointsCustomAttribute], requiringIdentifiers: Bool) -> [PointsCustomAttribute]
    {
        var seenNames = Set<String>()
        var result: [PointsCustomAttribute] = []
        for attribute in attributes
        {
            let name = attribute.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty,
                  !requiringIdentifiers || isIdentifier(name),
                  seenNames.insert(name).inserted,
                  result.count < AttributeName.customIndices.count
            else { continue }
            result.append(PointsCustomAttribute(name: name, components: min(max(attribute.components, 1), 4)))
        }
        return result
    }

    /// A letter or underscore, then letters, digits or underscores.
    static func isIdentifier(_ name: String) -> Bool
    {
        guard let first = name.unicodeScalars.first, first == "_" || (first.isASCII && first.properties.isAlphabetic) else { return false }
        return name.unicodeScalars.allSatisfy { $0 == "_" || ($0.isASCII && ($0.properties.isAlphabetic || $0.properties.numericType != nil)) }
    }
}

/// Which per-point streams Compose Points takes and Decompose Points gives. Positions are always there.
public struct PointsSettings: NodeSettings
{
    public var hasNormals: Bool
    public var hasColors: Bool
    public var hasSizes: Bool
    public var hasTexcoords: Bool
    /// Per-point scale along each axis (canonical `scale`), as splats and instances carry.
    public var hasScales: Bool
    /// Per-point orientation as a quaternion (canonical `rotation`), as splats and instances carry.
    public var hasRotations: Bool
    /// Adds the topology: strip starts, lengths and closings, and indices.
    public var hasStrips: Bool
    /// In order: they take the custom slots in this order.
    public var customAttributes: [PointsCustomAttribute]
    /// Gives each point where it was last frame, for velocity and motion blur: last frame's
    /// positions, matched by index, unless Previous Positions is wired.
    public var tracksMotion: Bool
    /// Adds a Previous Positions input, for points whose indices don't stay put from frame to
    /// frame, such as particles Stream Compact packs: carry each one's previous position alongside it.
    public var hasPreviousPositions: Bool

    public init(hasNormals: Bool, hasColors: Bool, hasSizes: Bool, hasTexcoords: Bool, hasScales: Bool, hasRotations: Bool,
                hasStrips: Bool, customAttributes: [PointsCustomAttribute], tracksMotion: Bool = true, hasPreviousPositions: Bool = false)
    {
        self.hasNormals = hasNormals
        self.hasColors = hasColors
        self.hasSizes = hasSizes
        self.hasTexcoords = hasTexcoords
        self.hasScales = hasScales
        self.hasRotations = hasRotations
        self.hasStrips = hasStrips
        self.customAttributes = customAttributes
        self.tracksMotion = tracksMotion
        self.hasPreviousPositions = hasPreviousPositions
    }

    // Saved before motion tracking existed: tracked, with no Previous Positions input.
    public init(from decoder: any Decoder) throws
    {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.hasNormals = try container.decode(Bool.self, forKey: .hasNormals)
        self.hasColors = try container.decode(Bool.self, forKey: .hasColors)
        self.hasSizes = try container.decode(Bool.self, forKey: .hasSizes)
        self.hasTexcoords = try container.decode(Bool.self, forKey: .hasTexcoords)
        self.hasScales = try container.decodeIfPresent(Bool.self, forKey: .hasScales) ?? false
        self.hasRotations = try container.decodeIfPresent(Bool.self, forKey: .hasRotations) ?? false
        self.hasStrips = try container.decode(Bool.self, forKey: .hasStrips)
        self.customAttributes = try container.decode([PointsCustomAttribute].self, forKey: .customAttributes)
        self.tracksMotion = try container.decodeIfPresent(Bool.self, forKey: .tracksMotion) ?? true
        self.hasPreviousPositions = try container.decodeIfPresent(Bool.self, forKey: .hasPreviousPositions) ?? false
    }

    /// Positions only.
    public static let positionsOnly = PointsSettings(hasNormals: false,
                                                     hasColors: false,
                                                     hasSizes: false,
                                                     hasTexcoords: false,
                                                     hasScales: false,
                                                     hasRotations: false,
                                                     hasStrips: false,
                                                     customAttributes: [],
                                                     tracksMotion: false,
                                                     hasPreviousPositions: false)

    /// The same settings with custom attributes Points can take (see `PointsCustomAttribute.normalized`).
    func normalized() -> PointsSettings
    {
        var result = self
        result.customAttributes = PointsCustomAttribute.normalized(customAttributes, requiringIdentifiers: false)
        return result
    }
}

// MARK: - Node

/// Builds published Points from streams without copying: each attribute is a stream's own buffer.
public final class ComposePointsNode: Node
{
    override public class var name: String { "Compose Points" }
    override public class var nodeType: Node.NodeType { .Points }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String { "Builds points from streams without copying them: positions, and the normals, colors, sizes, texture coordinates, scales, rotations, custom attributes and topology its settings add. Inverse of Decompose Points. Every stream must have the same count; an unwired attribute is left out. Turn arrays into streams with Array to Stream. Draw the points with Points Geometry. Track Motion gives each point last frame's position by index, for velocity and motion blur; for points whose order changes, such as packed particles, wire Previous Positions instead." }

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
    private static let previousPositionsPortName = "inputPreviousPositions"
    private static let stripStartsPortName = "inputStripStarts"
    private static let stripLengthsPortName = "inputStripLengths"
    private static let stripsClosedPortName = "inputStripsClosed"
    private static let indicesPortName = "inputIndices"
    private static let customPortPrefix = "inputCustom."
    /// The component count is part of the key, so a key's port type never changes.
    private static func customPortName(_ attribute: PointsCustomAttribute) -> String
    {
        customPortPrefix + attribute.name + "." + String(attribute.components)
    }

    private static func streamType(components: Int) -> PortType
    {
        switch components
        {
        case 1: return .Stream(elementType: .Float)
        case 2: return .Stream(elementType: .Vector2)
        case 3: return .Stream(elementType: .Vector3)
        default: return .Stream(elementType: .Vector4)
        }
    }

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
    /// then orders them: Positions, the standard attributes, custom attributes, strips, output.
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
        if settings.hasPreviousPositions
        {
            wanted.append((Self.previousPositionsPortName, "Previous Positions", .Stream(elementType: .Vector3),
                           "Where each point was last frame, for velocity and motion blur. Unwired, Track Motion matches last frame's positions by index"))
        }
        for attribute in settings.customAttributes
        {
            wanted.append((Self.customPortName(attribute), attribute.name, Self.streamType(components: attribute.components),
                           "One \(attribute.name) per point"))
        }
        if settings.hasStrips
        {
            wanted.append((Self.stripStartsPortName, "Strip Starts", .Array(portType: .Int),
                           "Where each strip starts, in order. Empty: each starts where the last ended, the first at 0"))
            wanted.append((Self.stripLengthsPortName, "Strip Lengths", .Array(portType: .Int),
                           "How many points each strip takes, in order. Empty, with no Indices: every point in order, unstripped"))
            wanted.append((Self.stripsClosedPortName, "Strips Closed", .Array(portType: .Bool),
                           "Whether each strip returns to its first point. A strip past the end of this is open"))
            wanted.append((Self.indicesPortName, "Indices", .Array(portType: .Int),
                           "Points in the order they connect, instead of strips when not empty. Not with a GPU count"))
        }

        let wantedNames = Set(wanted.map({ $0.name }))
        let dynamicNames = [Self.normalsPortName, Self.colorsPortName, Self.sizesPortName, Self.texcoordsPortName,
                            Self.scalesPortName, Self.rotationsPortName, Self.previousPositionsPortName,
                            Self.stripStartsPortName, Self.stripLengthsPortName, Self.stripsClosedPortName, Self.indicesPortName]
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
        case stripsWithGPUCount

        var message: String
        {
            switch self
            {
            case .partialStream: return "Positions covers only part of its buffer; Points can't draw part of a stream yet"
            case .countsDiffer(let name): return "\(name) has a different count from Positions"
            case .stripsWithGPUCount: return "Strips or Indices can't be used with a count the GPU wrote"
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
        try appendPreviousPositions(positions: positions, path: path, commandBuffer: commandBuffer, to: &attributes)
        for custom in settings.customAttributes
        {
            let portName = Self.customPortName(custom)
            switch custom.components
            {
            case 1: try appendAttribute(.custom(custom.name), portName: portName, displayName: custom.name, as: Float.self, count: count, to: &attributes)
            case 2: try appendAttribute(.custom(custom.name), portName: portName, displayName: custom.name, as: simd_float2.self, count: count, to: &attributes)
            case 3: try appendAttribute(.custom(custom.name), portName: portName, displayName: custom.name, as: simd_float3.self, count: count, to: &attributes)
            default: try appendAttribute(.custom(custom.name), portName: portName, displayName: custom.name, as: simd_float4.self, count: count, to: &attributes)
            }
        }

        let topology = topology()
        switch count
        {
        case .known:
            return try Satin.Points(attributes: attributes, topology: topology, bounds: .unknown)
        case let .gpu(arguments, _):
            guard case .implicit = topology else { throw AssemblyProblem.stripsWithGPUCount }
            return try Satin.Points(attributes: attributes, topology: .implicit, bounds: .unknown,
                                    drawArguments: arguments)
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

    /// Indices when there are any; else strips from Strip Starts, Strip Lengths and Strips Closed;
    /// else every point in order. Points rejects strips out of order or range, and indices past the end.
    private func topology() -> PointTopology
    {
        guard pointsSettings.hasStrips else { return .implicit }
        let indices = intArray(Self.indicesPortName)
        if !indices.isEmpty
        {
            return .indexed(ContiguousArray(indices.map { UInt32(clamping: $0) }))
        }
        let lengths = intArray(Self.stripLengthsPortName)
        guard !lengths.isEmpty else { return .implicit }
        let starts = intArray(Self.stripStartsPortName)
        let closed = (findPort(named: Self.stripsClosedPortName) as NodePort<ContiguousArray<Bool>>?)?.value ?? []
        var strips = ContiguousArray<PointStrip>()
        var nextStart = 0
        for (index, length) in lengths.enumerated()
        {
            let start = index < starts.count ? max(starts[index], 0) : nextStart
            let end = start + max(length, 0)
            strips.append(PointStrip(range: start ..< end, closed: index < closed.count && closed[index]))
            nextStart = end
        }
        return .strips(strips)
    }

    private func intArray(_ portName: String) -> ContiguousArray<Int>
    {
        (findPort(named: portName) as NodePort<ContiguousArray<Int>>?)?.value ?? []
    }

    // MARK: Settings View

    @MainActor
    @Observable final class SettingsModel
    {
        var settings: PointsSettings
        {
            didSet
            {
                guard let node, settings != node.pointsSettings else { return }
                node.setSettings(settings)
            }
        }

        private weak var node: ComposePointsNode?

        init(node: ComposePointsNode)
        {
            self.node = node
            self.settings = node.pointsSettings
        }

        func refreshFromNode()
        {
            guard let node, settings != node.pointsSettings else { return }
            settings = node.pointsSettings
        }
    }

    /// Nil until a settings view asks for it.
    private var _settingsModelStorage: SettingsModel?

    var settingsModel: SettingsModel
    {
        performOnMainSync
        {
            if let model = _settingsModelStorage { return model }
            let model = SettingsModel(node: self)
            _settingsModelStorage = model
            return model
        }
    }

    override public func providesSettingsView() -> Bool { true }

    override public func settingsView() -> AnyView
    {
        performOnMainSync { AnyView(PointsSettingsView(model: settingsModel)) }
    }

    override public var settingsSize: SettingsViewSize { .Medium }
}

struct PointsSettingsView: View
{
    @Bindable var model: ComposePointsNode.SettingsModel

    var body: some View
    {
        PointsSettingsForm(settings: $model.settings,
                           caption: "Positions are always an input. Turn on the other per-point streams these points carry.",
                           showsMotion: true)
    }
}

/// The toggles and custom attributes of a `PointsSettings`, for every node that takes one.
struct PointsSettingsForm: View
{
    @Binding var settings: PointsSettings
    let caption: String
    /// Track Motion and Previous Positions, for a node that publishes points.
    var showsMotion = false

    var body: some View
    {
        VStack(alignment: .leading)
        {
            Text(caption)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Toggle("Normals", isOn: $settings.hasNormals)
            Toggle("Colors", isOn: $settings.hasColors)
            Toggle("Sizes", isOn: $settings.hasSizes)
            Toggle("Texture Coordinates", isOn: $settings.hasTexcoords)
            Toggle("Scales", isOn: $settings.hasScales)
            Toggle("Rotations", isOn: $settings.hasRotations)
            Toggle("Strips", isOn: $settings.hasStrips)

            if showsMotion
            {
                Divider()
                Toggle("Track Motion", isOn: $settings.tracksMotion)
                    .help("Gives each point where it was last frame, matched by index, for velocity and motion blur")
                Toggle("Previous Positions", isOn: $settings.hasPreviousPositions)
                    .help("An input for each point's previous position, for points whose order changes, such as particles Stream Compact packs")
            }

            Divider()

            PointsCustomAttributesEditor(attributes: $settings.customAttributes)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
    }
}

/// Lists custom point attributes, removes them, and adds one by name and component count.
struct PointsCustomAttributesEditor: View
{
    @Binding var attributes: [PointsCustomAttribute]
    @State private var newAttributeName = ""
    @State private var newAttributeComponents = 1

    var body: some View
    {
        VStack(alignment: .leading)
        {
            Text("Custom Attributes")
                .font(.headline)
            ForEach(attributes, id: \.name)
            { attribute in
                PointsCustomAttributeRow(attribute: attribute)
                {
                    attributes.removeAll { $0.name == attribute.name }
                }
            }

            HStack
            {
                TextField("Name", text: $newAttributeName)
                Picker("Components", selection: $newAttributeComponents)
                {
                    ForEach(1 ... 4, id: \.self) { components in
                        Text(components, format: .number).tag(components)
                    }
                }
                .labelsHidden()
                Button("Add", systemImage: "plus")
                {
                    attributes.append(PointsCustomAttribute(name: newAttributeName, components: newAttributeComponents))
                    newAttributeName = ""
                }
                .disabled(newAttributeName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
    }
}

private struct PointsCustomAttributeRow: View
{
    let attribute: PointsCustomAttribute
    let remove: () -> Void

    var body: some View
    {
        HStack
        {
            Text(attribute.name)
            Spacer()
            Text("\(attribute.components) components")
                .foregroundStyle(.secondary)
            Button("Remove", systemImage: "minus", action: remove)
                .labelStyle(.iconOnly)
        }
    }
}
