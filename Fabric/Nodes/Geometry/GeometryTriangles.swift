//
//  GeometryTriangles.swift
//  Fabric
//

import Foundation
import Metal
import Satin
import simd

/// Any Geometry's triangles as a compute kernel reads them: positions, and normals and texture
/// coordinates when it has them, through the geometry's own buffers, without copying.
///
/// Every layout a geometry binds is read: separate or interleaved buffers, published attributes at
/// their offset and stride, float32 or float16, indexed (uint16 or uint32) or not. A GPU-written
/// count (`Geometry.drawArguments`) limits the vertices to the live ones, so a geometry a GPU pass
/// built, such as Points to Line Geometry's, reads no stale tail. Triangle lists only.
///
/// Posed and skinned geometry reads as it draws: a posed view (Transform Pieces' output) owns no
/// vertices, so its source's are read, and a skinned geometry's positions and normals are moved by
/// its joint palette on the GPU, as Satin's shaders do (linear blend, up to four joints).
///
/// Kernels include `source` (after `StreamKernel.preamble`), declare `parameters(firstBuffer:)` and
/// start with `initializer(name:)`, then read `name.triangleCount()`, `name.triangle(t, v)` and
/// `name.position(v)`, `normal(v)`, `texcoord(v)`.
struct GeometryTriangles
{
    enum ReadError: Error, CustomStringConvertible
    {
        case notTriangles
        case noPositions
        case noPaletteBuffer

        var description: String
        {
            switch self
            {
            case .notTriangles: return "The geometry isn't a triangle list"
            case .noPositions: return "The geometry has no positions this node can read (float or half, 3 or 4 components)"
            case .noPaletteBuffer: return "Could not upload the geometry's pose"
            }
        }
    }

    /// Matches `FabricGeometryInfo`.
    struct Info
    {
        var positions: StreamKernel.Layout
        var normals: StreamKernel.Layout
        var texcoords: StreamKernel.Layout
        /// Joint indices: scalar 3 uint8, 4 uint16, 5 uint32; `reserved0` holds the component count.
        var joints: StreamKernel.Layout
        /// Joint weights: float or half; `reserved0` holds the component count.
        var weights: StreamKernel.Layout
        /// 0 none, 1 uint16, 2 uint32.
        var indexType: UInt32
        var indexCount: UInt32
        var hasNormals: UInt32
        var hasTexcoords: UInt32
        var empty: UInt32
        var skinned: UInt32
        var jointCount: UInt32
        var reserved0: UInt32 = 0
    }

    private struct Attribute
    {
        let buffer: MTLBuffer
        let layout: StreamKernel.Layout
    }

    private let positions: Attribute
    private let normals: Attribute?
    private let texcoords: Attribute?
    private let indexBuffer: MTLBuffer?
    private let liveCount: PointsDrawArguments?
    private let joints: Attribute?
    private let weights: Attribute?
    /// The pose, one float4x4 per joint, when skinned.
    private let palette: MTLBuffer?
    let info: Info

    /// The most triangles the geometry can hold; the kernel's `triangleCount()` is how many are live.
    let triangleCapacity: Int

    /// `allocator` holds the pose of a skinned geometry for the GPU.
    init(geometry: Geometry, allocator: GPUAllocator) throws
    {
        guard geometry.primitiveType == .triangle else { throw ReadError.notTriangles }
        // Uploads CPU-written attributes and indices that changed, so their buffers exist. A posed
        // view updates its source.
        geometry.update()

        // The geometry that owns the vertices: a posed view's source, otherwise the geometry itself.
        let source = geometry.skinningSource

        guard let positions = Self.attribute(.Position, of: source, components: 3) else { throw ReadError.noPositions }
        var positionLayout = positions.layout
        liveCount = source.drawArguments
        if liveCount != nil { positionLayout.hasGPUCount = 1 }
        self.positions = Attribute(buffer: positions.buffer, layout: positionLayout)
        normals = Self.attribute(.Normal, of: source, components: 3)
        texcoords = Self.attribute(.Texcoord, of: source, components: 2)

        var indexType: UInt32 = 0
        var indexCount = 0
        // A GPU count only draws without indices (Satin draws it unindexed), so indices then don't apply.
        if liveCount == nil, let buffer = source.indexBuffer, let type = source.indexType
        {
            indexType = type == .uint16 ? 1 : 2
            indexCount = source.indexCount
            indexBuffer = buffer
        }
        else
        {
            indexBuffer = nil
        }

        // The pose, as the geometry draws with it: the posed view's palette over its source's joints.
        var joints: Attribute?
        var weights: Attribute?
        var palette: MTLBuffer?
        var jointCount = 0
        if geometry.isSkinned, let jointPalette = geometry.jointPalette,
           let jointAttribute = Self.jointAttribute(of: source),
           let weightAttribute = Self.attribute(.JointWeights, of: source, components: 1)
        {
            let matrices = jointPalette.matrices
            let buffer = try allocator.makeBuffer(length: matrices.count * MemoryLayout<simd_float4x4>.stride,
                                                  memoryClass: .cpuWrites, label: "Geometry Pose")
            matrices.withUnsafeBytes { bytes in
                if let address = bytes.baseAddress { buffer.contents().copyMemory(from: address, byteCount: bytes.count) }
            }
            joints = jointAttribute
            weights = weightAttribute
            palette = buffer
            jointCount = matrices.count
        }
        self.joints = joints
        self.weights = weights
        self.palette = palette

        let empty = Layout.empty
        info = Info(positions: positionLayout,
                    normals: normals?.layout ?? empty,
                    texcoords: texcoords?.layout ?? empty,
                    joints: joints?.layout ?? empty,
                    weights: weights?.layout ?? empty,
                    indexType: indexType,
                    indexCount: UInt32(indexCount),
                    hasNormals: normals == nil ? 0 : 1,
                    hasTexcoords: texcoords == nil ? 0 : 1,
                    empty: source.drawsNothing ? 1 : 0,
                    skinned: palette == nil ? 0 : 1,
                    jointCount: UInt32(jointCount))
        triangleCapacity = source.drawsNothing ? 0 : (indexType != 0 ? indexCount : Int(positionLayout.capacity)) / 3
    }

    private enum Layout
    {
        static let empty = StreamKernel.Layout(capacity: 0, stride: 0, offset: 0, scalar: 0, hasGPUCount: 0)
    }

    /// The attribute in `index`'s slot with at least `components` float or half components: a
    /// published one as published, any other through the geometry's vertex layout and buffers.
    private static func attribute(_ index: VertexAttributeIndex, of geometry: Geometry, components: Int) -> Attribute?
    {
        if let published = geometry.getAttribute(index) as? PublishedAttribute
        {
            let layout = published.layout
            guard layout.components >= components, let scalar = scalarCode(layout.scalar) else { return nil }
            return Attribute(buffer: published.buffer,
                             layout: StreamKernel.Layout(capacity: UInt32(published.count), stride: UInt32(layout.byteStride),
                                                         offset: UInt32(layout.byteOffset), scalar: scalar, hasGPUCount: 0,
                                                         reserved0: UInt32(min(layout.components, 4))))
        }

        let descriptor = geometry.vertexDescriptor
        guard let attribute = descriptor.attributes[index.rawValue],
              let format = formatCode(attribute.format), format.components >= components,
              let bufferIndex = VertexBufferIndex(rawValue: attribute.bufferIndex),
              let buffer = geometry.vertexBuffers[bufferIndex],
              let stride = descriptor.layouts[attribute.bufferIndex]?.stride, stride > 0
        else { return nil }

        let count = geometry.getAttribute(index)?.count ?? geometry.vertexCount
        return Attribute(buffer: buffer,
                         layout: StreamKernel.Layout(capacity: UInt32(count), stride: UInt32(stride), offset: UInt32(attribute.offset),
                                                     scalar: format.scalar, hasGPUCount: 0, reserved0: UInt32(format.components)))
    }

    /// The joint indices: unsigned 8, 16 or 32-bit, one to four per vertex.
    private static func jointAttribute(of geometry: Geometry) -> Attribute?
    {
        if let published = geometry.getAttribute(.JointIndices) as? PublishedAttribute
        {
            let layout = published.layout
            let scalar: UInt32
            switch layout.scalar
            {
            case .uint8: scalar = 3
            case .uint16: scalar = 4
            case .uint32: scalar = 5
            default: return nil
            }
            return Attribute(buffer: published.buffer,
                             layout: StreamKernel.Layout(capacity: UInt32(published.count), stride: UInt32(layout.byteStride),
                                                         offset: UInt32(layout.byteOffset), scalar: scalar, hasGPUCount: 0,
                                                         reserved0: UInt32(min(layout.components, 4))))
        }

        let descriptor = geometry.vertexDescriptor
        let format: (scalar: UInt32, components: Int)
        guard let attribute = descriptor.attributes[VertexAttributeIndex.JointIndices.rawValue] else { return nil }
        switch attribute.format
        {
        case .uchar: format = (3, 1)
        case .uchar2: format = (3, 2)
        case .uchar3: format = (3, 3)
        case .uchar4: format = (3, 4)
        case .ushort: format = (4, 1)
        case .ushort2: format = (4, 2)
        case .ushort3: format = (4, 3)
        case .ushort4: format = (4, 4)
        case .uint: format = (5, 1)
        case .uint2: format = (5, 2)
        case .uint3: format = (5, 3)
        case .uint4: format = (5, 4)
        default: return nil
        }
        guard let bufferIndex = VertexBufferIndex(rawValue: attribute.bufferIndex),
              let buffer = geometry.vertexBuffers[bufferIndex],
              let stride = descriptor.layouts[attribute.bufferIndex]?.stride, stride > 0
        else { return nil }
        let count = geometry.getAttribute(.JointIndices)?.count ?? geometry.vertexCount
        return Attribute(buffer: buffer,
                         layout: StreamKernel.Layout(capacity: UInt32(count), stride: UInt32(stride), offset: UInt32(attribute.offset),
                                                     scalar: format.scalar, hasGPUCount: 0, reserved0: UInt32(format.components)))
    }

    /// `FabricStreamData`'s scalar codes: 0 float32, 1 float16.
    private static func scalarCode(_ scalar: AttributeScalar) -> UInt32?
    {
        switch scalar
        {
        case .float32: return 0
        case .float16: return 1
        default: return nil
        }
    }

    private static func formatCode(_ format: MTLVertexFormat) -> (scalar: UInt32, components: Int)?
    {
        switch format
        {
        case .float: return (0, 1)
        case .float2: return (0, 2)
        case .float3: return (0, 3)
        case .float4: return (0, 4)
        case .half: return (1, 1)
        case .half2: return (1, 2)
        case .half3: return (1, 3)
        case .half4: return (1, 4)
        default: return nil
        }
    }

    /// How many buffers `parameters(firstBuffer:)` declares and `bind` binds.
    static let bufferCount = 9

    /// Binds what `parameters(firstBuffer:)` declares, from `firstBuffer`: `bufferCount` buffers.
    func bind(encoder: MTLComputeCommandEncoder, firstBuffer: Int, placeholder: MTLBuffer)
    {
        encoder.setBuffer(positions.buffer, offset: 0, index: firstBuffer)
        encoder.setBuffer(liveCount?.buffer ?? placeholder, offset: liveCount?.offset ?? 0, index: firstBuffer + 1)
        encoder.setBuffer(normals?.buffer ?? placeholder, offset: 0, index: firstBuffer + 2)
        encoder.setBuffer(texcoords?.buffer ?? placeholder, offset: 0, index: firstBuffer + 3)
        encoder.setBuffer(indexBuffer ?? placeholder, offset: 0, index: firstBuffer + 4)
        var info = info
        encoder.setBytes(&info, length: MemoryLayout<Info>.stride, index: firstBuffer + 5)
        encoder.setBuffer(joints?.buffer ?? placeholder, offset: 0, index: firstBuffer + 6)
        encoder.setBuffer(weights?.buffer ?? placeholder, offset: 0, index: firstBuffer + 7)
        encoder.setBuffer(palette ?? placeholder, offset: 0, index: firstBuffer + 8)
    }

    // MARK: Metal

    /// `bufferCount` buffers from `firstBuffer`, for a kernel's parameter list.
    static func parameters(firstBuffer: Int) -> String
    {
        """
            device const uchar *geometryPositions [[buffer(\(firstBuffer))]],
            device const uint *geometryLiveCount [[buffer(\(firstBuffer + 1))]],
            device const uchar *geometryNormals [[buffer(\(firstBuffer + 2))]],
            device const uchar *geometryTexcoords [[buffer(\(firstBuffer + 3))]],
            device const uchar *geometryIndices [[buffer(\(firstBuffer + 4))]],
            constant FabricGeometryInfo &geometryInfo [[buffer(\(firstBuffer + 5))]],
            device const uchar *geometryJoints [[buffer(\(firstBuffer + 6))]],
            device const uchar *geometryWeights [[buffer(\(firstBuffer + 7))]],
            device const float4x4 *geometryPalette [[buffer(\(firstBuffer + 8))]],
        """
    }

    /// Declares `name`, a `FabricGeometry`, from the parameters.
    static func initializer(name: String) -> String
    {
        "    const FabricGeometry \(name) = fabricGeometry(geometryPositions, geometryLiveCount, geometryNormals, geometryTexcoords, geometryIndices, geometryInfo, geometryJoints, geometryWeights, geometryPalette);"
    }

    /// `FabricGeometry`, after `StreamKernel.preamble`.
    static let source = """
    struct FabricGeometryInfo {
        FabricStreamLayout positions;
        FabricStreamLayout normals;
        FabricStreamLayout texcoords;
        FabricStreamLayout joints;
        FabricStreamLayout weights;
        uint indexType;
        uint indexCount;
        uint hasNormals;
        uint hasTexcoords;
        uint empty;
        uint skinned;
        uint jointCount;
        uint reserved0;
    };

    struct FabricGeometry {
        FabricStreamData positions;
        FabricStreamData normals;
        FabricStreamData texcoords;
        device const uchar *indices;
        FabricStreamData weights;
        device const uchar *joints;
        FabricStreamLayout jointLayout;
        device const float4x4 *palette;
        uint indexType;
        uint indexCount;
        uint jointCount;
        bool hasNormals;
        bool hasTexcoords;
        bool empty;
        bool skinned;

        /// Live vertices: a GPU-written count when the geometry has one.
        uint vertexCount() const { return positions.count(); }

        uint triangleCount() const {
            if (empty) { return 0; }
            return (indexType != 0 ? indexCount : vertexCount()) / 3;
        }

        uint index(uint i) const {
            return indexType == 1 ? uint(((device const ushort *)indices)[i]) : ((device const uint *)indices)[i];
        }

        /// Triangle `t`'s vertices in `v`; false when one isn't a live vertex (a restart or bad index).
        bool triangle(uint t, thread uint3 &v) const {
            v = indexType != 0 ? uint3(index(3 * t), index(3 * t + 1), index(3 * t + 2)) : uint3(3 * t, 3 * t + 1, 3 * t + 2);
            return all(v < uint3(vertexCount()));
        }

        uint joint(uint v, uint c) const {
            device const uchar *element = joints + jointLayout.offset + v * jointLayout.stride;
            if (jointLayout.scalar == 3) { return uint(element[c]); }
            if (jointLayout.scalar == 4) { return uint(((device const ushort *)element)[c]); }
            return ((device const uint *)element)[c];
        }

        /// The vertex's skin matrix: its joints' pose matrices blended by weight, as Satin's shaders do.
        float4x4 skin(uint v) const {
            float4x4 matrix = float4x4(0.0);
            const uint count = min(min(jointLayout.reserved0, weights.layout.reserved0), 4u);
            for (uint c = 0; c < count; ++c) {
                matrix += weights.component(v, c) * palette[min(joint(v, c), jointCount - 1)];
            }
            return matrix;
        }

        /// Where the vertex draws, in the geometry's space: posed when skinned.
        float3 position(uint v) const {
            const float3 rest = float3(positions.component(v, 0), positions.component(v, 1), positions.component(v, 2));
            return skinned ? (skin(v) * float4(rest, 1.0)).xyz : rest;
        }

        float3 normal(uint v) const {
            if (!hasNormals) { return float3(0.0); }
            const float3 rest = float3(normals.component(v, 0), normals.component(v, 1), normals.component(v, 2));
            if (!skinned) { return rest; }
            const float4x4 matrix = skin(v);
            return float3x3(matrix[0].xyz, matrix[1].xyz, matrix[2].xyz) * rest;
        }

        float2 texcoord(uint v) const {
            return hasTexcoords ? float2(texcoords.component(v, 0), texcoords.component(v, 1)) : float2(0.0);
        }
    };

    inline FabricGeometry fabricGeometry(device const uchar *positions, device const uint *liveCount,
                                         device const uchar *normals, device const uchar *texcoords,
                                         device const uchar *indices, constant FabricGeometryInfo &info,
                                         device const uchar *joints, device const uchar *weights, device const float4x4 *palette) {
        FabricGeometry geometry;
        geometry.positions.data = positions;
        geometry.positions.gpuCount = liveCount;
        geometry.positions.layout = info.positions;
        geometry.normals.data = normals;
        geometry.normals.gpuCount = liveCount;
        geometry.normals.layout = info.normals;
        geometry.texcoords.data = texcoords;
        geometry.texcoords.gpuCount = liveCount;
        geometry.texcoords.layout = info.texcoords;
        geometry.indices = indices;
        geometry.indexType = info.indexType;
        geometry.indexCount = info.indexCount;
        geometry.hasNormals = info.hasNormals != 0;
        geometry.hasTexcoords = info.hasTexcoords != 0;
        geometry.empty = info.empty != 0;
        geometry.joints = joints;
        geometry.jointLayout = info.joints;
        geometry.weights.data = weights;
        geometry.weights.gpuCount = liveCount;
        geometry.weights.layout = info.weights;
        geometry.palette = palette;
        geometry.jointCount = max(info.jointCount, 1u);
        geometry.skinned = info.skinned != 0;
        return geometry;
    }
    """
}
