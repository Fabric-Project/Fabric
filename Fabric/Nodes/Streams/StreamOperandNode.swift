//
//  StreamOperandNode.swift
//  Fabric
//

import Foundation
import Metal
import Satin
import SwiftUI
import simd

/// Where an operand comes from: one value for every element, or a stream.
public enum StreamOperandSource: String, CaseIterable, Codable, Sendable
{
    case value = "Value"
    case stream = "Stream"
}

/// The settings of a node with Value-or-Stream operands: its element type, as the strategy, and
/// each operand's source by its key. These change the ports; the operation and toggles are
/// parameters, as they don't.
public struct StreamOperandSettings: StrategySettings
{
    public var strategy: String
    public var sources: [String: StreamOperandSource]

    public init(strategy: String, sources: [String: StreamOperandSource])
    {
        self.strategy = strategy
        self.sources = sources
    }
}

/// An on-off parameter of a whole node, such as Stream Range's Invert: read by the kernel as a
/// `bool` named `key`, the same for every element.
public struct StreamOperandToggle: Equatable
{
    public let key: String
    public let name: String
    public let description: String
    public let defaultValue: Bool

    public init(key: String, name: String, description: String, defaultValue: Bool)
    {
        self.key = key
        self.name = name
        self.description = description
        self.defaultValue = defaultValue
    }
}

/// One secondary operand: `key` names it in the kernel, a Metal identifier, and its ports;
/// `valueType` is its type, the stream's element type in Stream mode.
public struct StreamOperand: Equatable
{
    public let key: String
    public let name: String
    public let valueType: PortType
    public let description: String
    /// What a new Value port starts at; nil for the type's own default.
    public let defaultValue: PortValue?

    public init(key: String, name: String, valueType: PortType, description: String, defaultValue: PortValue? = nil)
    {
        self.key = key
        self.name = name
        self.valueType = valueType
        self.description = description
        self.defaultValue = defaultValue
    }

    public static func == (lhs: StreamOperand, rhs: StreamOperand) -> Bool
    {
        lhs.key == rhs.key && lhs.name == rhs.name && lhs.valueType == rhs.valueType && lhs.description == rhs.description
    }
}

/// Elementwise GPU nodes of a primary stream, A, and secondary operands, each a value for every
/// element or a stream, chosen in Settings. A sets the count. An operand stream with one element
/// applies to every element; any other count than A's gives no elements, checked on the GPU when a
/// GPU pass wrote a count. Subclasses name the operands and write the kernel's body.
///
/// The operation and toggles are parameter ports, read by the kernel each frame, so changing one
/// compiles nothing and keeps every port. Only the element type and the sources are settings.
///
/// An operand's value is kept while its source is Stream, saved with the node, and given back when
/// it is Value again.
open class StreamOperandNode: StrategyNode
{
    override open class var nodeType: Node.NodeType { .Streams }
    override open class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override open class var nodeTimeMode: Node.TimeMode { .None }

    // MARK: Subclass hooks

    /// The operations, the Operation port's choices, the first its default; empty for a node with one.
    open class var operations: [String] { [] }

    /// The Operation port's name and description.
    open class var operationLabel: String { "Operation" }
    open class var operationDescription: String { "What to compute for each element" }

    /// The node's on-off parameters.
    open class var toggles: [StreamOperandToggle] { [] }

    /// The primary stream's element type for `strategy`.
    open func primaryType(for strategy: PortType) -> PortType { strategy }

    /// The primary stream's key, naming it in the kernel and its port, as an operand's key does,
    /// and its port's name and description.
    open var primaryKey: String { "a" }
    open var primaryName: String { "A" }
    open var primaryDescription: String { "The stream to compute from, one Result element per element" }

    /// The secondary operands for `strategy`, the same for every operation, as the operation is a
    /// parameter and can't change the ports.
    open func operands(for strategy: PortType) -> [StreamOperand] { [] }

    /// Result's element type for `strategy`.
    open func resultType(for strategy: PortType) -> PortType { strategy }

    open var resultDescription: String { "One element per element of A" }

    /// Metal statements that assign `value`, of `resultType`'s Metal type, from `primaryKey` and
    /// each operand's key, already read for this element, for `operation`, "" for a node with none.
    /// The kernel picks among the operations' bodies by the Operation port. `helpers` go before the
    /// kernels.
    open func kernelBody(for strategy: PortType, operation: String) -> String { "value = a;" }
    open func kernelHelpers(for strategy: PortType) -> String { "" }

    /// A warning about the operands' values, checked when an input changes; nil for none. Only
    /// Value operands can be checked here, as a stream's elements stay on the GPU.
    open func valueWarning() -> String? { nil }

    // MARK: State

    /// Changed by apply(_:), through setSource(_:for:) or setSettings(_:).
    public private(set) var sources: [String: StreamOperandSource]

    /// The Operation port; nil for a node with one operation.
    public var inputOperation: ParameterPort<String>? { findPort(named: Self.operationPortName) }

    /// The operation, through the Operation port; "" for a node with one.
    public var operation: String
    {
        get { inputOperation?.value ?? Self.operations.first ?? "" }
        set { inputOperation?.value = newValue }
    }

    /// Toggle `key`'s port, `inputInvert` for `invert`.
    public func togglePort(_ key: String) -> ParameterPort<Bool>? { findPort(named: Self.streamPortName(key)) }

    /// The element type, as the strategy names it.
    public var elementType: PortType { strategyOption(as: PortType.self) ?? .Float }

    /// The operands of the current element type.
    public var currentOperands: [StreamOperand] { operands(for: elementType) }

    /// Where an operand comes from when the settings don't say.
    open func defaultSource(for key: String) -> StreamOperandSource { .value }

    public func source(of key: String) -> StreamOperandSource { sources[key] ?? defaultSource(for: key) }

    /// Operand values set aside while their source is Stream.
    private var rememberedValues: [String: PortValue] = [:]

    private let kernel = ComputeKernel()
    private var kernelChanged = true
    private var countStatus: NodeStatus?
    private var valueStatus: NodeStatus?
    private lazy var placeholder: MTLBuffer? = context.device.makeBuffer(length: 16, options: .storageModeShared)
    private var emptyAttribute: PublishedAttribute?
    private var layoutScratch = ContiguousArray<StreamKernel.Layout>()
    private var valueScratch = ContiguousArray<simd_float4x4>(repeating: simd_float4x4(), count: StreamOperandNode.maximumOperands)

    // Resolved when the ports change, so execution looks up nothing.
    private var resolvedPrimary: (any GPUStreamPort)?
    private var resolvedStreams: [(any GPUStreamPort)?] = []
    private var resolvedValues: [(index: Int, port: Port, type: PortType)] = []
    private var resolvedOutput: (any GPUStreamPort)?
    private var resolvedOperation: ParameterPort<String>?
    private var resolvedToggles: [ParameterPort<Bool>?] = []

    private static let functionNames = ["streamOperationKernel", "streamOperandCount"]
    private static let operationPortName = "inputOperation"

    // MARK: Init and settings

    override open class func registerPorts(context: Context) -> [(name: String, port: Port)]
    {
        var ports = super.registerPorts(context: context)
        if let first = operations.first
        {
            ports.append((operationPortName, ParameterPort(parameter: StringParameter(operationLabel, first, operations, .dropdown, operationDescription))))
        }
        for toggle in toggles
        {
            ports.append((streamPortName(toggle.key), ParameterPort(parameter: BoolParameter(toggle.name, toggle.defaultValue, .toggle, toggle.description))))
        }
        return ports
    }

    public required init(context: Context)
    {
        self.sources = [:]
        super.init(context: context)
    }

    override public init(context: Context, initialStrategy: String)
    {
        self.sources = [:]
        super.init(context: context, initialStrategy: initialStrategy)
    }

    public init(context: Context, sources: [String: StreamOperandSource], initialStrategy: String)
    {
        self.sources = sources
        super.init(context: context, initialStrategy: initialStrategy)
    }

    public convenience init(context: Context, settings: StreamOperandSettings)
    {
        self.init(context: context, sources: settings.sources, initialStrategy: settings.strategy)
    }

    private enum OperandCodingKeys: String, CodingKey
    {
        case sources
        case rememberedOperandValues
    }

    public required init(from decoder: any Decoder) throws
    {
        let container = try decoder.container(keyedBy: OperandCodingKeys.self)
        self.sources = try container.decodeIfPresent([String: StreamOperandSource].self, forKey: .sources) ?? [:]
        let remembered = try container.decodeIfPresent([String: RememberedValue].self, forKey: .rememberedOperandValues) ?? [:]
        self.rememberedValues = remembered.compactMapValues(\.portValue)
        try super.init(from: decoder)
    }

    override open func encode(to encoder: Encoder) throws
    {
        try super.encode(to: encoder)
        // Only values set aside: a Value port saves its own.
        let remembered = rememberedValues.compactMapValues(RememberedValue.init)
        guard !remembered.isEmpty else { return }
        var container = encoder.container(keyedBy: OperandCodingKeys.self)
        try container.encode(remembered, forKey: .rememberedOperandValues)
    }

    override open var settings: (any NodeSettings)?
    {
        StreamOperandSettings(strategy: strategyName, sources: sources)
    }

    override open func apply(_ settings: any NodeSettings)
    {
        guard let settings = settings as? StreamOperandSettings else { return }
        sources = settings.sources
        // Rebuilds the ports, and compiles, for the sources too.
        super.apply(settings)
        performOnMainAsync { [weak self] in self?._operandModelStorage?.refreshFromNode() }
    }

    /// Changes one operand's source and keeps the rest.
    public func setSource(_ source: StreamOperandSource, for key: String)
    {
        var sources = self.sources
        sources[key] = source
        setSettings(StreamOperandSettings(strategy: strategyName, sources: sources))
    }

    // MARK: Ports

    override open func rebuildPorts(forStrategy strategy: (any NodeStrategyOption)?)
    {
        super.rebuildPorts(forStrategy: strategy)
        guard let strategy = strategy as? PortType else { return }
        let operands = operands(for: strategy)

        let primaryPortName = Self.streamPortName(primaryKey)
        addOrReplaceDynamicPortPreservingIdentity(name: primaryPortName, displayName: primaryName,
                                                  portType: .Stream(elementType: primaryType(for: strategy)),
                                                  kind: .Inlet, description: primaryDescription)
        let parameterNames = (Self.operations.isEmpty ? [] : [Self.operationPortName]) + Self.toggles.map { Self.streamPortName($0.key) }
        // Streams first, then parameters: the operation and toggles, then operands given as values.
        var streamNames = [primaryPortName]
        var valueNames: [String] = []
        for operand in operands
        {
            let streamName = Self.streamPortName(operand.key)
            let valueName = Self.valuePortName(operand.key)
            if source(of: operand.key) == .stream
            {
                setAsidePort(named: valueName, key: operand.key)
                addOrReplaceDynamicPortPreservingIdentity(name: streamName, displayName: operand.name, portType: .Stream(elementType: operand.valueType),
                                                          kind: .Inlet, description: operand.description + "; one element applies to every element")
                streamNames.append(streamName)
            }
            else
            {
                if let port: Port = findPort(named: streamName) { removePort(port) }
                let existing: Port? = findPort(named: valueName)
                let fresh = existing.map { $0.portType != operand.valueType || $0.name != operand.name } ?? true
                addOrReplaceDynamicPortPreservingIdentity(name: valueName, displayName: operand.name, portType: operand.valueType,
                                                          kind: .Inlet, description: operand.description)
                if fresh, let port: Port = findPort(named: valueName)
                {
                    if let remembered = rememberedValues[operand.key], Self.portType(of: remembered) == operand.valueType
                    {
                        port.sendBoxed(remembered, force: true)
                    }
                    else if let defaultValue = operand.defaultValue
                    {
                        port.sendBoxed(defaultValue, force: true)
                    }
                }
                rememberedValues[operand.key] = nil
                valueNames.append(valueName)
            }
        }
        var order = streamNames + parameterNames + valueNames
        // Operands this element type doesn't take.
        let wanted = Set(order)
        for port in ports where port.kind == .Inlet
        {
            guard let name = registryKey(of: port), !wanted.contains(name) else { continue }
            if let key = Self.operandKey(ofValuePortName: name) { setAsidePort(named: name, key: key) }
            else { removePort(port) }
        }

        addOrReplaceDynamicPortPreservingIdentity(name: "outputStream", displayName: "Result",
                                                  portType: .Stream(elementType: resultType(for: strategy)),
                                                  kind: .Outlet, description: resultDescription)
        order.append("outputStream")
        let reordered: [Port] = order.compactMap { name in let port: Port? = findPort(named: name); return port }
        if reordered.count == ports.count { reorderPorts(reordered) }

        let primary: Port? = findPort(named: primaryPortName)
        resolvedPrimary = primary as? any GPUStreamPort
        resolvedStreams = operands.filter { source(of: $0.key) == .stream }.map { operand in
            let port: Port? = findPort(named: Self.streamPortName(operand.key))
            return port as? any GPUStreamPort
        }
        resolvedValues = operands.enumerated().compactMap { index, operand in
            guard source(of: operand.key) == .value, let port: Port = findPort(named: Self.valuePortName(operand.key)) else { return nil }
            return (index, port, operand.valueType)
        }
        let output: Port? = findPort(named: "outputStream")
        resolvedOutput = output as? any GPUStreamPort
        resolvedOperation = inputOperation
        resolvedToggles = Self.toggles.map { togglePort($0.key) }

        if executionState != .disabled { compileKernel() }
    }

    /// `inputB` for the stream of operand `b`, `inputBValue` for its value.
    static func streamPortName(_ key: String) -> String { "input" + key.prefix(1).uppercased() + key.dropFirst() }
    static func valuePortName(_ key: String) -> String { streamPortName(key) + "Value" }

    /// The operand key a Value port's registry name was made from, nil for any other name.
    static func operandKey(ofValuePortName name: String) -> String?
    {
        guard name.hasPrefix("input"), name.hasSuffix("Value"), name.count > "inputValue".count else { return nil }
        let capitalized = name.dropFirst("input".count).dropLast("Value".count)
        return capitalized.prefix(1).lowercased() + capitalized.dropFirst()
    }

    /// Removes a Value port, keeping its value for when the operand is a value again.
    private func setAsidePort(named name: String, key: String)
    {
        guard let port: Port = findPort(named: name) else { return }
        if let value = port.snapshotValue() { rememberedValues[key] = value }
        removePort(port)
    }

    private static func portType(of value: PortValue) -> PortType?
    {
        switch value
        {
        case .Bool: return .Bool
        case .Int: return .Int
        case .Float: return .Float
        case .Vector2: return .Vector2
        case .Vector3: return .Vector3
        case .Vector4: return .Vector4
        case .Transform: return .Transform
        default: return nil
        }
    }

    // MARK: Kernel

    private func compileKernel()
    {
        kernel.compile(source: generatedSource(), functionNames: Self.functionNames, device: context.device)
        kernelChanged = true
        invalidatePresentation()
    }

    override open func enableExecution(renderer: GraphRenderer) throws
    {
        compileKernel()
        try super.enableExecution(renderer: renderer)
    }

    override open func disableExecution(renderer: GraphRenderer) throws
    {
        kernel.release()
        try super.disableExecution(renderer: renderer)
    }

    /// The element type, where there is a choice.
    override open func deriveSubtitle() -> String?
    {
        Self.strategyOptions.count > 1 ? strategyName : nil
    }

    override open func deriveStatuses() -> [NodeStatus]
    {
        [kernel.failure.map { NodeStatus.error($0) }, countStatus, valueStatus].compactMap { $0 }
    }

    /// The value of operand `key` while its source is Value; nil while it is a stream.
    public func operandValue(_ key: String) -> PortValue?
    {
        guard source(of: key) == .value, let port: Port = findPort(named: Self.valuePortName(key)) else { return nil }
        return port.snapshotValue()
    }

    private func setCountStatus(_ status: NodeStatus?)
    {
        guard status != countStatus else { return }
        countStatus = status
        invalidatePresentation()
    }

    /// The operation's index, each toggle as a bit in toggle order, and up to six operand values,
    /// each in a 4×4: a matrix whole, a vector or scalar in its first column, an Int by its bits.
    private struct Uniforms
    {
        var count: UInt32
        var operation: UInt32
        var toggles: UInt32
        var reserved: UInt32 = 0
        var values: (simd_float4x4, simd_float4x4, simd_float4x4, simd_float4x4, simd_float4x4, simd_float4x4)
    }

    static let maximumOperands = 6

    /// The kernel for the current element type and sources, every operation in it: one Result
    /// element per thread, and the GPU count check.
    func generatedSource() -> String
    {
        let strategy = elementType
        let operands = Array(currentOperands.prefix(Self.maximumOperands))
        let streamOperands = operands.filter { source(of: $0.key) == .stream }
        let fields = [StreamKernelField(name: primaryKey, elementType: primaryType(for: strategy))]
            + streamOperands.map { StreamKernelField(name: $0.key, elementType: $0.valueType) }
        let reads = operands.enumerated().map { index, operand -> String in
            let type = StreamKernel.metalType(operand.valueType)
            if source(of: operand.key) == .stream { return "    const \(type) \(operand.key) = fabricBroadcast(inputs.\(operand.key), id);" }
            return "    const \(type) \(operand.key) = \(Self.uniformExpression("uniforms.values[\(index)]", as: operand.valueType));"
        }.joined(separator: "\n")
        let checks = streamOperands.map { "    valid = valid && (inputs.\($0.key).count() == 1 || inputs.\($0.key).count() == live);" }.joined(separator: "\n")

        let uniforms = """
        struct StreamOperationUniforms {
            uint count;
            uint operation;
            uint toggles;
            uint reserved;
            float4x4 values[6];
        };
        """
        let helpers = """
        template <typename Stream>
        auto fabricBroadcast(thread const Stream &stream, uint id) -> decltype(stream.read(0)) {
            return stream.count() == 1 ? stream.read(0) : stream.read(id);
        }

        \(kernelHelpers(for: strategy))

        // MTLDrawPrimitivesIndirectArguments: A's count when every operand stream has one element or
        // A's count, else none.
        kernel void streamOperandCount(constant StreamOperationUniforms &uniforms [[buffer(0)]],
            device uint *record [[buffer(1)]],
        \(StreamKernel.inputParameters(fields, firstBuffer: 2))
            uint id [[thread_position_in_grid]]) {
        \(StreamKernel.inputsInitializer(structName: "StreamOperationInputs", fields: fields))
            if (id != 0) { return; }
            const uint live = inputs.\(primaryKey).count();
            bool valid = true;
        \(checks)
            record[0] = valid ? live : 0u;
            record[1] = 1u;
            record[2] = 0u;
            record[3] = 0u;
        }
        """
        let primaryRead = "    const \(StreamKernel.metalType(primaryType(for: strategy))) \(primaryKey) = inputs.\(primaryKey).read(id);"
        let toggleReads = Self.toggles.enumerated().map { index, toggle in
            "    const bool \(toggle.key) = (uniforms.toggles & \(1 << index)u) != 0u;"
        }.joined(separator: "\n")
        return StreamOperationKernel.source(inputs: fields, uniforms: uniforms, helpers: helpers, outputType: resultType(for: strategy),
                                            body: [toggleReads, primaryRead, reads, operationBody(for: strategy)]
                                                .filter { !$0.isEmpty }.joined(separator: "\n"))
    }

    /// Every operation's body in a switch on the Operation port's index, the first as the default;
    /// the one body for a node with no operations. The index is the same for every element.
    private func operationBody(for strategy: PortType) -> String
    {
        let operations = Self.operations
        guard let first = operations.first else { return kernelBody(for: strategy, operation: "") }
        let cases = operations.indices.dropFirst().map { index in
            "    case \(index)u: {\n\(kernelBody(for: strategy, operation: operations[index]))\n    } break;"
        }.joined(separator: "\n")
        return """
            switch (uniforms.operation) {
        \(cases)
            default: {
        \(kernelBody(for: strategy, operation: first))
            } break;
            }
        """
    }

    /// `matrix`, a `float4x4` uniform, as a value of `type`'s Metal type.
    private static func uniformExpression(_ matrix: String, as type: PortType) -> String
    {
        switch type
        {
        case .Transform: return matrix
        case .Bool: return "(\(matrix)[0].x != 0.0)"
        case .Int: return "as_type<int>(\(matrix)[0].x)"
        case .Vector2: return "\(matrix)[0].xy"
        case .Vector3: return "\(matrix)[0].xyz"
        case .Vector4: return "\(matrix)[0]"
        default: return "\(matrix)[0].x"
        }
    }

    /// The value `port` holds as its uniform 4×4.
    private static func uniformMatrix(from port: Port, type: PortType) -> simd_float4x4
    {
        var matrix = simd_float4x4()
        switch port.snapshotValue()
        {
        case .Transform(let value): matrix = value
        case .Bool(let value): matrix.columns.0.x = value ? 1 : 0
        case .Int(let value): matrix.columns.0.x = Float(bitPattern: UInt32(bitPattern: Int32(clamping: value)))
        case .Float(let value): matrix.columns.0.x = value
        case .Vector2(let value): matrix.columns.0 = simd_float4(value.x, value.y, 0, 0)
        case .Vector3(let value): matrix.columns.0 = simd_float4(value, 0)
        case .Vector4(let value): matrix.columns.0 = value
        default: if type == .Transform { matrix = matrix_identity_float4x4 }
        }
        return matrix
    }

    // MARK: Execute

    override open func execute(renderer: GraphRenderer,
                               executionInfo: GraphExecutionInfo,
                               renderPassDescriptor: MTLRenderPassDescriptor,
                               commandBuffer: MTLCommandBuffer) throws
    {
        let kernelJustChanged = kernelChanged
        kernelChanged = false
        let inputsChanged = ports.contains { $0.kind == .Inlet && $0.valueDidChange }
        guard kernelJustChanged || inputsChanged, let output = resolvedOutput else { return }

        let warning = valueWarning().map { NodeStatus.warning($0) }
        if warning != valueStatus
        {
            valueStatus = warning
            invalidatePresentation()
        }

        guard let primary = resolvedPrimary?.currentStream, let pipelines = kernel.pipelines,
              pipelines.count == Self.functionNames.count, let placeholder
        else
        {
            setCountStatus(nil)
            output.clearStream()
            return
        }
        let streams = resolvedStreams.map { $0?.currentStream }

        // Known counts are checked here; a count a GPU pass wrote, on the GPU.
        var countError: String?
        var needsGPUCount = false
        if case .gpu = primary.count { needsGPUCount = true }
        for stream in streams
        {
            guard let stream else
            {
                countError = "Connect every operand stream, or set its source to Value"
                continue
            }
            switch (primary.count, stream.count)
            {
            case (.known(let primaryCount), .known(let operandCount)):
                if operandCount != 1, operandCount != primaryCount
                {
                    countError = "Each operand stream must have one element or as many as \(primaryName)"
                }
            default:
                needsGPUCount = true
            }
        }
        setCountStatus(countError.map { .error($0) })
        let count: GPUStreamCount = countError == nil ? primary.count : .known(0)

        let storage = StreamKernel.outputStorage(resultType(for: elementType))
        let layout = AttributeLayout(scalar: storage.scalar, components: storage.components, byteOffset: 0, byteStride: storage.byteStride)
        guard count.capacity > 0 else
        {
            if emptyAttribute?.layout != layout { emptyAttribute = PublishedAttribute(adopting: placeholder, layout: layout, count: 0) }
            if let emptyAttribute { try output.sendStream(attribute: emptyAttribute, count: .known(0)) }
            return
        }

        let capacity = count.capacity
        let allocator = context.gpuAllocator
        let buffer = try allocator.makeBuffer(length: capacity * storage.byteStride, memoryClass: .gpuOnly, label: Self.name)
        var record: MTLBuffer?
        if needsGPUCount
        {
            record = try allocator.makeBuffer(length: PointsDrawArguments.recordLength, memoryClass: .gpuOnly, label: Self.name + " Count")
        }

        for index in valueScratch.indices { valueScratch[index] = simd_float4x4() }
        for value in resolvedValues where value.index < Self.maximumOperands
        {
            valueScratch[value.index] = Self.uniformMatrix(from: value.port, type: value.type)
        }
        let operationIndex = resolvedOperation.flatMap { port in Self.operations.firstIndex(of: port.value ?? "") } ?? 0
        var toggleBits: UInt32 = 0
        for (index, port) in resolvedToggles.enumerated() where port?.value == true { toggleBits |= 1 << UInt32(index) }
        var uniforms = Uniforms(count: UInt32(capacity), operation: UInt32(operationIndex), toggles: toggleBits, values: (valueScratch[0], valueScratch[1], valueScratch[2],
                                                                         valueScratch[3], valueScratch[4], valueScratch[5]))

        guard let encoder = commandBuffer.makeComputeCommandEncoder() else
        {
            throw FabricError(.execution(.gpu), severity: .recoverable, message: "Unable to encode \(Self.name)")
        }
        encoder.label = Self.name
        encoder.setBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 0)
        StreamKernel.bind(streams: [Optional(primary)] + streams, encoder: encoder, firstBuffer: 2, placeholder: placeholder, layouts: &layoutScratch)
        if let record
        {
            encoder.setComputePipelineState(pipelines[1])
            encoder.setBuffer(record, offset: 0, index: 1)
            encoder.dispatchThreads(MTLSize(width: 1, height: 1, depth: 1), threadsPerThreadgroup: MTLSize(width: 1, height: 1, depth: 1))
        }
        encoder.setBuffer(buffer, offset: 0, index: 1)
        BaseGPUPointsNode.dispatchPerPoint(encoder, pipeline: pipelines[0], count: capacity)
        encoder.endEncoding()

        let outputCount: GPUStreamCount = try record.map { .gpu(try PointsDrawArguments(buffer: $0, offset: 0), capacity: capacity) } ?? .known(capacity)
        try output.sendStream(attribute: PublishedAttribute(adopting: buffer, layout: layout, count: capacity), count: outputCount)
    }

    // MARK: Settings view

    override open var settingsSize: SettingsViewSize { .Small }

    override open func settingsView() -> AnyView
    {
        performOnMainSync { AnyView(StreamOperandSettingsView(node: self, model: operandModel)) }
    }

    @MainActor
    @Observable final class OperandModel
    {
        private(set) var operands: [StreamOperand] = []
        /// Each current operand's source, defaults resolved.
        private(set) var sources: [String: StreamOperandSource] = [:]
        private weak var node: StreamOperandNode?

        init(node: StreamOperandNode)
        {
            self.node = node
            self.operands = node.currentOperands
            self.sources = Self.resolvedSources(of: node)
        }

        private static func resolvedSources(of node: StreamOperandNode) -> [String: StreamOperandSource]
        {
            Dictionary(uniqueKeysWithValues: node.currentOperands.map { ($0.key, node.source(of: $0.key)) })
        }

        func source(of key: String) -> StreamOperandSource { sources[key] ?? .value }

        func setSource(_ source: StreamOperandSource, for key: String)
        {
            node?.setSource(source, for: key)
        }

        func refreshFromNode()
        {
            guard let node else { return }
            operands = node.currentOperands
            sources = Self.resolvedSources(of: node)
        }
    }

    /// Nil until a settings view asks for it.
    private var _operandModelStorage: OperandModel?

    var operandModel: OperandModel
    {
        performOnMainSync
        {
            if let model = _operandModelStorage { return model }
            let model = OperandModel(node: self)
            _operandModelStorage = model
            return model
        }
    }
}

/// An operand value as the node saves it while its port is set aside.
private struct RememberedValue: Codable
{
    var type: String
    var numbers: [Double]

    init?(_ value: PortValue)
    {
        switch value
        {
        case .Bool(let bool): type = PortType.Bool.rawValue; numbers = [bool ? 1 : 0]
        case .Int(let int): type = PortType.Int.rawValue; numbers = [Double(int)]
        case .Float(let float): type = PortType.Float.rawValue; numbers = [Double(float)]
        case .Vector2(let vector): type = PortType.Vector2.rawValue; numbers = [vector.x, vector.y].map(Double.init)
        case .Vector3(let vector): type = PortType.Vector3.rawValue; numbers = [vector.x, vector.y, vector.z].map(Double.init)
        case .Vector4(let vector): type = PortType.Vector4.rawValue; numbers = [vector.x, vector.y, vector.z, vector.w].map(Double.init)
        case .Transform(let matrix):
            type = PortType.Transform.rawValue
            numbers = [matrix.columns.0, matrix.columns.1, matrix.columns.2, matrix.columns.3].flatMap { [$0.x, $0.y, $0.z, $0.w] }.map(Double.init)
        default: return nil
        }
    }

    var portValue: PortValue?
    {
        let floats = numbers.map(Float.init)
        switch PortType(rawValue: type)
        {
        case .Bool where numbers.count == 1: return .Bool(numbers[0] != 0)
        case .Int where numbers.count == 1: return .Int(Int(numbers[0]))
        case .Float where numbers.count == 1: return .Float(floats[0])
        case .Vector2 where numbers.count == 2: return .Vector2(simd_float2(floats[0], floats[1]))
        case .Vector3 where numbers.count == 3: return .Vector3(simd_float3(floats[0], floats[1], floats[2]))
        case .Vector4 where numbers.count == 4: return .Vector4(simd_float4(floats[0], floats[1], floats[2], floats[3]))
        case .Transform where numbers.count == 16:
            return .Transform(simd_float4x4(simd_float4(floats[0 ..< 4]), simd_float4(floats[4 ..< 8]),
                                            simd_float4(floats[8 ..< 12]), simd_float4(floats[12 ..< 16])))
        default: return nil
        }
    }
}

private struct StreamOperandSettingsView: View
{
    let node: StreamOperandNode
    @Bindable var model: StreamOperandNode.OperandModel

    var body: some View
    {
        VStack(alignment: .leading)
        {
            if type(of: node).strategyOptions.count > 1
            {
                StrategyPickerView(model: node.strategySettingsModel)
            }

            ForEach(model.operands, id: \.key) { operand in
                Picker("\(operand.name) Source", selection: Binding(get: { model.source(of: operand.key) },
                                                                     set: { model.setSource($0, for: operand.key) }))
                {
                    ForEach(StreamOperandSource.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .controlSize(.small)
            }
        }
        .padding()
    }
}
