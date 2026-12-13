//
//  PointsPublishing.swift
//  Fabric
//

import Foundation
import Metal
import Satin

/// Publishing loaded arrays as Points attributes. Loaded clouds are static, so each attribute gets
/// its own shared buffer rather than the frame allocator's heaps, which are sized for per-frame data
/// and cap well below a large scene.
enum PointsPublishing
{
    /// `values` in a new shared buffer on `device`, as `count` elements of `components` `scalar`s,
    /// packed. Empty `values` still get a buffer one element long, so the attribute always binds.
    static func attribute<T>(_ values: [T], scalar: AttributeScalar, components: Int,
                             count: Int, label: String, device: MTLDevice) throws -> PublishedAttribute
    {
        let stride = scalar.byteSize * components
        let length = max(values.count * MemoryLayout<T>.stride, stride)
        let buffer: MTLBuffer?
        if values.isEmpty
        {
            buffer = device.makeBuffer(length: length, options: .storageModeShared)
        }
        else
        {
            buffer = values.withUnsafeBytes { device.makeBuffer(bytes: $0.baseAddress!, length: $0.count, options: .storageModeShared) }
        }
        guard let buffer else { throw SplatPublishError.outOfMemory(label) }
        buffer.label = label
        return PublishedAttribute(adopting: buffer,
                                  layout: AttributeLayout(scalar: scalar, components: components, byteOffset: 0, byteStride: stride),
                                  count: count)
    }
}
