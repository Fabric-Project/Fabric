//
//  EmptyStreamCache.swift
//  Fabric
//

import Foundation
import Metal
import Satin

/// Empty streams, one per layout, kept so a node with nothing to write sends the same empty stream
/// each time rather than a new one that would make everything downstream run again. Every stream
/// node sends its empty streams through one of these.
final class EmptyStreamCache
{
    /// One per layout sent; a node sends few, so finding one is a short scan.
    private var attributes = ContiguousArray<PublishedAttribute>()

    /// Sends the empty stream of `layout` on `output`, the same one each time, with `count`: a known
    /// zero, or the GPU count of an input whose capacity is zero.
    func send(layout: AttributeLayout, to output: (any GPUStreamPort)?, count: GPUStreamCount = .known(0), placeholder: MTLBuffer) throws
    {
        guard let output else { return }
        try output.sendStream(attribute: attribute(layout: layout, placeholder: placeholder), count: count)
    }

    private func attribute(layout: AttributeLayout, placeholder: MTLBuffer) -> PublishedAttribute
    {
        if let cached = attributes.first(where: { $0.layout == layout }) { return cached }
        let attribute = PublishedAttribute(adopting: placeholder, layout: layout, count: 0)
        attributes.append(attribute)
        return attribute
    }
}
