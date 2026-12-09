//
//  GPUCountReadback.swift
//  Fabric
//

import Foundation
import Metal
import Satin

/// Sends a stream's count and capacity as Ints, for Stream Count and Points Count. Capacity and a
/// count the CPU knows are sent at once; a count a GPU pass wrote is copied where the CPU can read
/// it, in graph order, and sent in the same frame (waiting for the GPU) or a later one, as the
/// node's execution policy says.
enum GPUCountReadback
{
    static func send(_ count: GPUStreamCount, policy: Node.ExecutionPolicy, from node: Node,
                     count countOutput: NodePort<Int>, capacity capacityOutput: NodePort<Int>,
                     renderer: GraphRenderer, commandBuffer: MTLCommandBuffer) throws
    {
        // A read still on its way is for an older count; this one replaces it.
        node.cancelPendingCompletions()
        capacityOutput.send(count.capacity)

        switch count
        {
        case .known(let known):
            countOutput.send(known)
        case let .gpu(arguments, capacity):
            let readback = try node.context.gpuAllocator.makeBuffer(length: MemoryLayout<UInt32>.stride, memoryClass: .cpuReads,
                                                                    label: "Count Readback")
            guard let blit = commandBuffer.makeBlitCommandEncoder() else
            {
                throw FabricError(.execution(.gpu), severity: .recoverable, message: "Unable to encode the count readback")
            }
            blit.copy(from: arguments.buffer, sourceOffset: arguments.offset, to: readback, destinationOffset: 0, size: MemoryLayout<UInt32>.stride)
            blit.endEncoding()

            let deliver = {
                countOutput.send(min(Int(readback.contents().load(as: UInt32.self)), capacity), force: true)
            }
            if policy == .synchronous
            {
                try renderer.waitForGPUResults(commandBuffer: commandBuffer)
                deliver()
            }
            else
            {
                try commandBuffer.addCompletion(deliver)
            }
        }
    }

}
