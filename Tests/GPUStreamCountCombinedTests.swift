import Testing
import Metal
import Satin
@testable import Fabric

/// One rule for reading several streams together, whichever is wired first: the longest sets the
/// count, and a shorter one repeats its last element.
@Suite("Stream count combined")
struct GPUStreamCountCombinedTests
{
    private func known(_ count: Int, difference: GPUStreamCount.Combined.Difference? = nil) -> GPUStreamCount.Combined
    {
        GPUStreamCount.Combined(count: .known(count), capacity: count, difference: difference)
    }

    @Test("A one-element stream applies to every element, wired first or last, without a warning")
    func oneElementAppliesToEvery()
    {
        #expect(GPUStreamCount.combined([.known(1), .known(1000)]) == known(1000))
        #expect(GPUStreamCount.combined([.known(1000), .known(1)]) == known(1000))
        #expect(GPUStreamCount.combined([.known(1), .known(1000), .known(1)]) == known(1000))
        #expect(GPUStreamCount.combined([.known(1), .known(1)]) == known(1))
    }

    @Test("Unwired inputs take no part; none wired is no count")
    func unwiredTakeNoPart()
    {
        #expect(GPUStreamCount.combined([nil, .known(5), nil]) == known(5))
        #expect(GPUStreamCount.combined([nil, nil]) == nil)
        #expect(GPUStreamCount.combined([]) == nil)
    }

    @Test("The longest count wins, and the difference names the shortest and the longest")
    func longestWins()
    {
        #expect(GPUStreamCount.combined([.known(5), .known(6)])
                == known(6, difference: .init(shorter: 0, longer: 1, shorterIsEmpty: false)))
        #expect(GPUStreamCount.combined([.known(1), .known(6), .known(5)])
                == known(6, difference: .init(shorter: 2, longer: 1, shorterIsEmpty: false)))
        #expect(GPUStreamCount.combined([.known(5), nil, .known(1), .known(0)])
                == known(5, difference: .init(shorter: 3, longer: 0, shorterIsEmpty: true)))
    }

    @Test("The warning says the shorter repeats its last element, or an empty one its default")
    func warningWording()
    {
        let shorter = GPUStreamCount.Combined.Difference(shorter: 0, longer: 1, shorterIsEmpty: false)
        let empty = GPUStreamCount.Combined.Difference(shorter: 0, longer: 1, shorterIsEmpty: true)
        #expect(shorter.warning(shorterName: "A", longerName: "B") == "A is shorter than B, so its last element repeats")
        #expect(empty.warning(shorterName: "A", longerName: "B") == "A is empty, so its default applies alongside B")
    }

    @Test("Counts the GPU wrote are shared when they read one record; otherwise the GPU decides")
    func gpuCounts() throws
    {
        guard let device = MTLCreateSystemDefaultDevice(),
              let first = device.makeBuffer(length: PointsDrawArguments.recordLength, options: .storageModeShared),
              let second = device.makeBuffer(length: PointsDrawArguments.recordLength, options: .storageModeShared)
        else { return }
        let gpu = GPUStreamCount.gpu(try PointsDrawArguments(buffer: first, offset: 0), capacity: 8)
        let otherGPU = GPUStreamCount.gpu(try PointsDrawArguments(buffer: second, offset: 0), capacity: 4)

        #expect(GPUStreamCount.combined([gpu, .known(1), gpu]) == .init(count: gpu, capacity: 8, difference: nil))
        #expect(GPUStreamCount.combined([gpu, otherGPU]) == .init(count: nil, capacity: 8, difference: nil))
        #expect(GPUStreamCount.combined([.known(3), gpu]) == .init(count: nil, capacity: 8, difference: nil))
        // Known counts that differ still warn, whatever the GPU wrote.
        #expect(GPUStreamCount.combined([gpu, .known(3), .known(5)])
                == .init(count: nil, capacity: 8, difference: .init(shorter: 1, longer: 2, shorterIsEmpty: false)))
    }
}
