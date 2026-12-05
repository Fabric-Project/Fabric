//
//  EmptyStreamCache.swift
//  Fabric
//

import Foundation
import Metal
import Satin

/// Empty streams, one per layout, kept so a node with nothing to write sends the same empty stream
/// each time rather than a new one that would make everything downstream run again.
final class EmptyStreamCache
{
    private var attributes: [String: PublishedAttribute] = [:]

    func send(to output: StreamKernel.ResolvedOutput, placeholder: MTLBuffer) throws
    {
        let key = "\(output.layout.scalar)-\(output.layout.components)-\(output.layout.byteStride)"
        let attribute = attributes[key] ?? PublishedAttribute(adopting: placeholder, layout: output.layout, count: 0)
        attributes[key] = attribute
        try output.port?.sendStream(attribute: attribute, count: .known(0))
    }
}
