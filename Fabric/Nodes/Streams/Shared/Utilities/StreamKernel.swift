//
//  StreamKernel.swift
//  Fabric
//

import Foundation
import Metal
import Satin
import simd

/// What stream inputs and outputs mean in a generated kernel: the Metal types that read them, the
/// buffers they bind to, and the ports that carry them. Shared by every stream node.
///
/// Public for plugins, which read streams the way core nodes do: put `preamble` in the kernel,
/// declare the inputs with `inputsStruct`, `inputParameters` and `inputsInitializer`, and bind them
/// with `bind(streams:)`. The readers then give each stream's valid count, a GPU-written one
/// included, clamped to its capacity, and read zero past it; `FabricCountRule` combines counts and
/// `fabricWriteCount` writes one.
public enum StreamKernel
{
    /// Each input binds a data buffer and a count buffer, so this many fit beside a kernel's own buffers.
    static let maximumInputs = 6

    /// The port for input `field`. Its element type is part of the key, so a key's port type never changes.
    static func inputPortName(_ field: StreamKernelField) -> String
    {
        "inputStream." + field.name + "." + field.elementTypeName
    }

    static func outputPortName(_ field: StreamKernelField) -> String
    {
        "outputStream." + field.name + "." + field.elementTypeName
    }

    /// The Metal type `read` returns, or an output field holds.
    static func metalType(_ elementType: PortType) -> String
    {
        switch elementType
        {
        case .Int: return "int"
        case .Vector2: return "float2"
        case .Vector3: return "float3"
        case .Vector4: return "float4"
        case .Transform: return "float4x4"
        case .Bool: return "bool"
        default: return "float"
        }
    }

    /// The reader struct for an input of `elementType`.
    static func readerType(_ elementType: PortType) -> String
    {
        switch elementType
        {
        case .Int: return "FabricIntStream"
        case .Vector2: return "FabricFloat2Stream"
        case .Vector3: return "FabricFloat3Stream"
        case .Vector4: return "FabricFloat4Stream"
        case .Transform: return "FabricFloat4x4Stream"
        case .Bool: return "FabricBoolStream"
        default: return "FabricFloatStream"
        }
    }

    /// How an output of one element type is stored: the buffer's Metal type, bytes per element,
    /// components, scalar, the field's starting value, and the expression that stores field `name`.
    struct OutputStorage
    {
        let bufferType: String
        let byteStride: Int
        let components: Int
        let scalar: AttributeScalar
        let defaultValue: String

        func store(_ expression: String) -> String
        {
            if scalar == .uint8 { return "uchar((\(expression)) ? 1 : 0)" }
            return bufferType == "float4" && components == 3 ? "float4(\(expression), 0.0)" : expression
        }
    }

    static func outputStorage(_ elementType: PortType) -> OutputStorage
    {
        switch elementType
        {
        case .Int: return OutputStorage(bufferType: "int", byteStride: 4, components: 1, scalar: .int32, defaultValue: "0")
        case .Vector2: return OutputStorage(bufferType: "float2", byteStride: 8, components: 2, scalar: .float32, defaultValue: "float2(0.0)")
        case .Vector3: return OutputStorage(bufferType: "float4", byteStride: 16, components: 3, scalar: .float32, defaultValue: "float3(0.0)")
        case .Vector4: return OutputStorage(bufferType: "float4", byteStride: 16, components: 4, scalar: .float32, defaultValue: "float4(0.0)")
        case .Transform: return OutputStorage(bufferType: "float4x4", byteStride: 64, components: 16, scalar: .float32, defaultValue: "float4x4(1.0)")
        case .Bool: return OutputStorage(bufferType: "uchar", byteStride: 1, components: 1, scalar: .uint8, defaultValue: "false")
        default: return OutputStorage(bufferType: "float", byteStride: 4, components: 1, scalar: .float32, defaultValue: "0.0")
        }
    }

    /// Readers for every element type. `count()` is how many elements are valid, a GPU-written
    /// count included; `read(id)` past it gives zero. Precision only changes how a read decodes.
    public static let preamble = """
    struct FabricStreamLayout {
        uint capacity;
        uint stride;
        uint offset;
        uint scalar;
        uint hasGPUCount;
        uint isWired;
        uint reserved1;
        uint reserved2;
    };

    struct FabricStreamData {
        device const uchar *data;
        device const uint *gpuCount;
        FabricStreamLayout layout;

        uint count() const {
            return layout.hasGPUCount != 0 ? min(gpuCount[0], layout.capacity) : layout.capacity;
        }

        // Scalar 0 is float32, 1 float16, 2 int32, 3 uint8.
        float component(uint id, uint index) const {
            device const uchar *element = data + layout.offset + id * layout.stride;
            if (layout.scalar == 1) { return float(((device const half *)element)[index]); }
            if (layout.scalar == 2) { return float(((device const int *)element)[index]); }
            if (layout.scalar == 3) { return float(element[index]); }
            return ((device const float *)element)[index];
        }

        int integer(uint id) const {
            return ((device const int *)(data + layout.offset + id * layout.stride))[0];
        }
    };

    // GPUStreamCount.combined on the GPU, for counts only the GPU knows: streams read together,
    // element by element, give the longest count; a shorter stream repeats its last element. A
    // one-element stream applies to every element, so it sets the count only when every stream has
    // one element. Unwired streams take no part, and nothing wired gives no elements.
    struct FabricCountRule {
        uint count = 0u;
        bool isWired = false;
        bool hasCount = false;

        void add(thread const FabricStreamData &stream) {
            if (stream.layout.isWired == 0) { return; }
            isWired = true;
            const uint streamCount = stream.count();
            if (streamCount == 1u) { return; }
            count = hasCount ? max(count, streamCount) : streamCount;
            hasCount = true;
        }

        uint result() const { return !isWired ? 0u : (hasCount ? count : 1u); }
    };

    // Writes a GPU count: a whole MTLDrawPrimitivesIndirectArguments record (count, one instance,
    // starting at 0), which Points draw by and every stream count is. Clamp count to the output's
    // capacity first.
    inline void fabricWriteCount(device uint *arguments, uint count) {
        arguments[0] = count;
        arguments[1] = 1;
        arguments[2] = 0;
        arguments[3] = 0;
    }

    // Element `id` of a stream read alongside longer ones: past its end it repeats its last
    // element, and an empty stream reads as zero.
    template <typename Stream>
    auto fabricRepeatLast(thread const Stream &stream, uint id) -> decltype(stream.read(0)) {
        const uint count = stream.count();
        return stream.read(count > 0 ? min(id, count - 1) : 0u);
    }

    struct FabricFloatStream {
        FabricStreamData stream;
        uint count() const { return stream.count(); }
        float read(uint id) const { return id < stream.count() ? stream.component(id, 0) : 0.0; }
    };

    struct FabricIntStream {
        FabricStreamData stream;
        uint count() const { return stream.count(); }
        int read(uint id) const { return id < stream.count() ? stream.integer(id) : 0; }
    };

    // One byte per element; any nonzero byte is true.
    struct FabricBoolStream {
        FabricStreamData stream;
        uint count() const { return stream.count(); }
        bool read(uint id) const { return id < stream.count() && stream.data[stream.layout.offset + id * stream.layout.stride] != 0; }
    };

    struct FabricFloat2Stream {
        FabricStreamData stream;
        uint count() const { return stream.count(); }
        float2 read(uint id) const {
            if (id >= stream.count()) { return float2(0.0); }
            return float2(stream.component(id, 0), stream.component(id, 1));
        }
    };

    struct FabricFloat3Stream {
        FabricStreamData stream;
        uint count() const { return stream.count(); }
        float3 read(uint id) const {
            if (id >= stream.count()) { return float3(0.0); }
            return float3(stream.component(id, 0), stream.component(id, 1), stream.component(id, 2));
        }
    };

    struct FabricFloat4Stream {
        FabricStreamData stream;
        uint count() const { return stream.count(); }
        float4 read(uint id) const {
            if (id >= stream.count()) { return float4(0.0); }
            return float4(stream.component(id, 0), stream.component(id, 1), stream.component(id, 2), stream.component(id, 3));
        }
    };

    // A transform, column by column; identity past the count.
    struct FabricFloat4x4Stream {
        FabricStreamData stream;
        uint count() const { return stream.count(); }
        float4x4 read(uint id) const {
            if (id >= stream.count()) { return float4x4(1.0); }
            float4x4 value;
            for (uint column = 0; column < 4; column++) {
                value[column] = float4(stream.component(id, column * 4), stream.component(id, column * 4 + 1),
                                       stream.component(id, column * 4 + 2), stream.component(id, column * 4 + 3));
            }
            return value;
        }
    };
    """

    /// `struct <name> { <reader> <field>; … };`, what the user's function receives as `inputs`.
    public static func inputsStruct(named name: String, fields: [StreamKernelField]) -> String
    {
        let members = fields.map { "    \(readerType($0.elementType)) \($0.name);" }.joined(separator: "\n")
        return "struct \(name) {\n\(members)\n};"
    }

    /// The kernel parameters for `fields`: a data and a count buffer each from `firstBuffer`, then
    /// their layouts. Each line ends with a comma.
    public static func inputParameters(_ fields: [StreamKernelField], firstBuffer: Int) -> String
    {
        guard !fields.isEmpty else { return "" }
        var lines: [String] = []
        for (index, field) in fields.enumerated()
        {
            lines.append("    device const uchar *\(field.name)StreamData [[buffer(\(firstBuffer + 2 * index))]],")
            lines.append("    device const uint *\(field.name)StreamCount [[buffer(\(firstBuffer + 2 * index + 1))]],")
        }
        lines.append("    constant FabricStreamLayout *streamLayouts [[buffer(\(firstBuffer + 2 * fields.count))]],")
        return lines.joined(separator: "\n")
    }

    /// Statements that fill `inputs`, a `<structName>`, from the kernel's parameters.
    public static func inputsInitializer(structName: String, fields: [StreamKernelField]) -> String
    {
        var lines = ["    \(structName) inputs;"]
        for (index, field) in fields.enumerated()
        {
            lines.append("    inputs.\(field.name).stream.data = \(field.name)StreamData;")
            lines.append("    inputs.\(field.name).stream.gpuCount = \(field.name)StreamCount;")
            lines.append("    inputs.\(field.name).stream.layout = streamLayouts[\(index)];")
        }
        return lines.joined(separator: "\n")
    }

    /// One input's layout as the kernel reads it (`FabricStreamLayout`).
    public struct Layout
    {
        var capacity: UInt32
        var stride: UInt32
        var offset: UInt32
        var scalar: UInt32
        var hasGPUCount: UInt32
        /// Nonzero for a stream that is wired, zero for the placeholder an unwired input binds.
        var isWired: UInt32 = 0
        var reserved1: UInt32 = 0
        var reserved2: UInt32 = 0
    }

    /// One output, resolved when the settings change: its port, how it is stored, and its label.
    struct ResolvedOutput
    {
        let port: (any GPUStreamPort)?
        let storage: OutputStorage
        let layout: AttributeLayout
        let label: String
    }

    /// The ports for `fields`, in order: resolved when the settings change, read every execution.
    static func resolveInputs(of node: Node, fields: [StreamKernelField]) -> [(any GPUStreamPort)?]
    {
        fields.map { field in
            let port: Port? = node.findPort(named: inputPortName(field))
            return port as? any GPUStreamPort
        }
    }

    static func resolveOutputs(of node: Node, fields: [StreamKernelField], labelPrefix: String) -> [ResolvedOutput]
    {
        fields.map { field in
            let port: Port? = node.findPort(named: outputPortName(field))
            let storage = outputStorage(field.elementType)
            return ResolvedOutput(port: port as? any GPUStreamPort,
                                  storage: storage,
                                  layout: AttributeLayout(scalar: storage.scalar, components: storage.components, byteOffset: 0, byteStride: storage.byteStride),
                                  label: labelPrefix + " " + field.name)
        }
    }

    /// Binds `streams`, in order, from `firstBuffer`, as `inputParameters` declares them; a missing
    /// stream binds `placeholder` with no elements, so reading it gives zero. `layouts` is scratch
    /// storage the caller keeps, so binding allocates nothing once it has grown.
    public static func bind(streams: [AnyGPUStream?], encoder: MTLComputeCommandEncoder, firstBuffer: Int, placeholder: MTLBuffer,
                     layouts: inout ContiguousArray<Layout>)
    {
        let inputs = streams
        guard !inputs.isEmpty else { return }
        layouts.removeAll(keepingCapacity: true)
        for (index, input) in inputs.enumerated()
        {
            guard let stream = input else
            {
                encoder.setBuffer(placeholder, offset: 0, index: firstBuffer + 2 * index)
                encoder.setBuffer(placeholder, offset: 0, index: firstBuffer + 2 * index + 1)
                layouts.append(Layout(capacity: 0, stride: 0, offset: 0, scalar: 0, hasGPUCount: 0))
                continue
            }
            let layout = stream.attribute.layout
            let scalar: UInt32
            switch layout.scalar
            {
            case .float16: scalar = 1
            case .int32: scalar = 2
            case .uint8: scalar = 3
            default: scalar = 0
            }
            encoder.setBuffer(stream.attribute.buffer, offset: 0, index: firstBuffer + 2 * index)
            switch stream.count
            {
            case .known(let count):
                encoder.setBuffer(placeholder, offset: 0, index: firstBuffer + 2 * index + 1)
                layouts.append(Layout(capacity: UInt32(count), stride: UInt32(layout.byteStride), offset: UInt32(layout.byteOffset),
                                      scalar: scalar, hasGPUCount: 0, isWired: 1))
            case let .gpu(arguments, capacity):
                encoder.setBuffer(arguments.buffer, offset: arguments.offset, index: firstBuffer + 2 * index + 1)
                layouts.append(Layout(capacity: UInt32(capacity), stride: UInt32(layout.byteStride), offset: UInt32(layout.byteOffset),
                                      scalar: scalar, hasGPUCount: 1, isWired: 1))
            }
        }
        layouts.withUnsafeBytes { bytes in
            if let address = bytes.baseAddress
            {
                encoder.setBytes(address, length: bytes.count, index: firstBuffer + 2 * inputs.count)
            }
        }
    }

    /// The count source's count, or `fallback` known elements: nil when there is nothing to write.
    static func count(from inputs: [(any GPUStreamPort)?], countSourceIndex: Int?, fallback: Int) -> GPUStreamCount?
    {
        if let countSourceIndex
        {
            guard let stream = inputs[countSourceIndex]?.currentStream, stream.count.capacity > 0 else { return nil }
            return stream.count
        }
        return fallback > 0 ? .known(fallback) : nil
    }

    /// Adds an input port for each of `fields` and removes stream inputs no field names, keeping
    /// each surviving port.
    static func syncInputPorts(of node: Node, fields: [StreamKernelField])
    {
        syncPorts(of: node, prefix: "inputStream.", wanted: fields.map { (inputPortName($0), $0, PortKind.Inlet) })
    }

    static func syncOutputPorts(of node: Node, fields: [StreamKernelField])
    {
        syncPorts(of: node, prefix: "outputStream.", wanted: fields.map { (outputPortName($0), $0, PortKind.Outlet) })
    }

    /// Adds a stream port named `prefix + field.name + "." + elementTypeName` for each of `fields`,
    /// shown as `displayPrefix + field.name`, and removes the ports with `prefix` no field names,
    /// keeping each surviving port.
    static func syncPorts(of node: Node, prefix: String, fields: [StreamKernelField], kind: PortKind, displayPrefix: String = "",
                          description: (StreamKernelField) -> String = { "The \($0.name) stream" })
    {
        syncPorts(of: node, prefix: prefix,
                  wanted: fields.map { (prefix + $0.name + "." + $0.elementTypeName, $0, kind) },
                  displayPrefix: displayPrefix, description: description)
    }

    private static func syncPorts(of node: Node, prefix: String, wanted: [(name: String, field: StreamKernelField, kind: PortKind)],
                                  displayPrefix: String = "", description: (StreamKernelField) -> String = { "The \($0.name) stream" })
    {
        let wantedNames = Set(wanted.map(\.name))
        for port in node.ports
        {
            guard let registryName = node.registryKey(of: port), registryName.hasPrefix(prefix), !wantedNames.contains(registryName) else { continue }
            node.removePort(port)
        }
        for port in wanted where (node.findPort(named: port.name) as Port?) == nil
        {
            let type = PortType.Stream(elementType: port.field.elementType)
            node.addDynamicPort(type.makeFreshPort(name: displayPrefix + port.field.name, kind: port.kind, description: description(port.field)),
                                name: port.name)
        }
    }
}
