//
//  GPUStream.swift
//  Fabric
//

import Foundation
import Metal
import Satin
import simd

/// How many elements of a stream are valid.
public enum GPUStreamCount: Equatable
{
    /// The CPU knows the count.
    case known(Int)
    /// A GPU pass wrote the count, as the vertex count of a whole draw-arguments record, which
    /// `PointsDrawArguments` checks lies inside its buffer; it is never more than `capacity`. Points
    /// draw by it directly, and `Points.drawArguments` is one as it is.
    case gpu(PointsDrawArguments, capacity: Int)

    /// The most elements the stream can hold.
    public var capacity: Int
    {
        switch self
        {
        case .known(let count): return count
        case .gpu(_, let capacity): return capacity
        }
    }

    /// Two GPU counts are the same count only when they read the same record: the same buffer at the
    /// same offset.
    public static func == (lhs: GPUStreamCount, rhs: GPUStreamCount) -> Bool
    {
        switch (lhs, rhs)
        {
        case let (.known(left), .known(right)):
            return left == right
        case let (.gpu(leftArguments, leftCapacity), .gpu(rightArguments, rightCapacity)):
            return leftArguments.isSameRecord(as: rightArguments) && leftCapacity == rightCapacity
        default:
            return false
        }
    }

    /// What reading several streams together, element by element, gives.
    public struct Combined: Equatable
    {
        /// The count, when the CPU can tell it: the longest known count, or the one GPU record every
        /// stream longer than one element shares. Nil when only the GPU can tell: a kernel then takes
        /// the longest by the same rule (`FabricCountRule`).
        public let count: GPUStreamCount?
        /// The most elements reading them together can give.
        public let capacity: Int
        /// Two known counts that differ, neither of one element: the shorter repeats its last
        /// element, which is allowed and worth a warning.
        public let difference: Difference?

        init(count: GPUStreamCount?, capacity: Int, difference: Difference?)
        {
            self.count = count
            self.capacity = capacity
            self.difference = difference
        }

        /// One stream's count, read alone.
        init(_ count: GPUStreamCount)
        {
            self.init(count: count, capacity: count.capacity, difference: nil)
        }

        /// A shorter stream read alongside a longer one.
        public struct Difference: Equatable
        {
            /// The positions, among the counts combined, of the shortest and the longest stream.
            public let shorter: Int
            public let longer: Int
            /// An empty stream has no last element: its default applies, as when it is unwired.
            public let shorterIsEmpty: Bool

            /// What the warning says, given the two streams' names.
            public func warning(shorterName: String, longerName: String) -> String
            {
                shorterIsEmpty
                    ? "\(shorterName) is empty, so its default applies alongside \(longerName)"
                    : "\(shorterName) is shorter than \(longerName), so its last element repeats"
            }
        }
    }

    /// The count of streams read together, element by element, whichever is wired first: the longest
    /// stream sets it, a shorter one repeats its last element, and an empty one reads as zero. A
    /// one-element stream applies to every element, so it sets the count only when every stream has
    /// one element. Nil counts are unwired inputs and take no part; nil when none is wired.
    ///
    /// Known counts are compared here. Counts the GPU wrote are the same when they read the same
    /// record; otherwise only the GPU can tell the longest, and `count` is nil, with a capacity as
    /// large as the largest of them could be.
    public static func combined(_ counts: [GPUStreamCount?]) -> Combined?
    {
        var isWired = false
        var longestKnown: (index: Int, count: Int)?
        var shortestKnown: (index: Int, count: Int)?
        var firstGPU: GPUStreamCount?
        var gpuCountsDiffer = false
        var capacity = 0
        for (index, count) in counts.enumerated()
        {
            guard let count else { continue }
            isWired = true
            if count == .known(1) { continue }
            capacity = Swift.max(capacity, count.capacity)
            switch count
            {
            case .known(let elements):
                if longestKnown.map({ elements > $0.count }) ?? true { longestKnown = (index, elements) }
                if shortestKnown.map({ elements < $0.count }) ?? true { shortestKnown = (index, elements) }
            case .gpu:
                if let firstGPU
                {
                    if count != firstGPU { gpuCountsDiffer = true }
                }
                else
                {
                    firstGPU = count
                }
            }
        }
        guard isWired else { return nil }

        var difference: Combined.Difference?
        if let longestKnown, let shortestKnown, shortestKnown.count < longestKnown.count
        {
            difference = Combined.Difference(shorter: shortestKnown.index, longer: longestKnown.index,
                                             shorterIsEmpty: shortestKnown.count == 0)
        }

        guard let firstGPU else
        {
            let count = GPUStreamCount.known(longestKnown?.count ?? 1)
            return Combined(count: count, capacity: count.capacity, difference: difference)
        }
        if gpuCountsDiffer || longestKnown != nil
        {
            return Combined(count: nil, capacity: capacity, difference: difference)
        }
        return Combined(count: firstGPU, capacity: firstGPU.capacity, difference: difference)
    }
}

/// A value a stream can carry: its logical type on ports and in kernels, and the storage it allows.
public protocol GPUStreamElement: PortValueRepresentable
{
    /// Components per element.
    static var streamComponents: Int { get }
    /// The scalar storage this element allows. The first is what new streams use.
    static var streamScalars: [AttributeScalar] { get }

    /// Copies `values` into a new attribute in the first of `streamScalars`. `clamped` is true when
    /// a value didn't fit that storage.
    static func publishStream(_ values: ContiguousArray<Self>, allocator: GPUAllocator) throws -> (attribute: PublishedAttribute, clamped: Bool)

    /// Reads `count` elements stored in `layout` from `bytes`, which the CPU can read.
    static func readStream(_ bytes: UnsafeRawPointer, layout: AttributeLayout, count: Int) -> ContiguousArray<Self>
}

extension GPUStreamElement
{
    /// Float elements copy as they are: float32, one element per value at the value's stride.
    public static func publishStream(_ values: ContiguousArray<Self>, allocator: GPUAllocator) throws -> (attribute: PublishedAttribute, clamped: Bool)
    {
        let attribute = try PublishedAttribute.publishing(values, scalar: .float32, components: streamComponents,
                                                          allocator: allocator, label: "Stream")
        return (attribute, false)
    }
}

extension Swift.Float: GPUStreamElement
{
    public static var streamComponents: Int { 1 }
    public static var streamScalars: [AttributeScalar] { [.float32, .float16] }

    public static func readStream(_ bytes: UnsafeRawPointer, layout: AttributeLayout, count: Int) -> ContiguousArray<Float>
    {
        ContiguousArray((0..<count).map { streamComponent(bytes, layout: layout, index: $0, component: 0) })
    }
}

/// Stored as int32. Publishing a Swift `Int` outside the int32 range clamps it.
extension Swift.Int: GPUStreamElement
{
    public static var streamComponents: Int { 1 }
    public static var streamScalars: [AttributeScalar] { [.int32] }

    public static func publishStream(_ values: ContiguousArray<Int>, allocator: GPUAllocator) throws -> (attribute: PublishedAttribute, clamped: Bool)
    {
        let range = Int(Int32.min)...Int(Int32.max)
        // Inside an Int extension, bare min and max are Int.min and Int.max.
        let stored = ContiguousArray(values.map { Int32(Swift.min(Swift.max($0, range.lowerBound), range.upperBound)) })
        let clamped = values.contains { !range.contains($0) }
        let attribute = try PublishedAttribute.publishing(stored, scalar: .int32, components: 1, allocator: allocator, label: "Stream")
        return (attribute, clamped)
    }

    public static func readStream(_ bytes: UnsafeRawPointer, layout: AttributeLayout, count: Int) -> ContiguousArray<Int>
    {
        ContiguousArray((0..<count).map { Int((bytes + layout.byteOffset + $0 * layout.byteStride).loadUnaligned(as: Int32.self)) })
    }
}

/// One float32 4×4 matrix per element, 64 bytes, column by column, as Metal's `float4x4` is: one
/// stream of transforms, not four streams of columns.
extension simd.simd_float4x4: GPUStreamElement
{
    public static var streamComponents: Int { 16 }
    public static var streamScalars: [AttributeScalar] { [.float32] }

    public static func readStream(_ bytes: UnsafeRawPointer, layout: AttributeLayout, count: Int) -> ContiguousArray<simd_float4x4>
    {
        ContiguousArray((0..<count).map { index in
            let column = { (column: Int) -> simd_float4 in
                simd_float4((0..<4).map { streamComponent(bytes, layout: layout, index: index, component: column * 4 + $0) })
            }
            return simd_float4x4(column(0), column(1), column(2), column(3))
        })
    }
}

/// Stored as one uint8 per element, 0 or 1; any nonzero byte reads as true. Swift's `Bool` layout
/// isn't the shader's, so the storage is named here.
extension Swift.Bool: GPUStreamElement
{
    public static var streamComponents: Int { 1 }
    public static var streamScalars: [AttributeScalar] { [.uint8] }

    public static func publishStream(_ values: ContiguousArray<Bool>, allocator: GPUAllocator) throws -> (attribute: PublishedAttribute, clamped: Bool)
    {
        let stored = ContiguousArray(values.map { UInt8($0 ? 1 : 0) })
        let attribute = try PublishedAttribute.publishing(stored, scalar: .uint8, components: 1, allocator: allocator, label: "Stream")
        return (attribute, false)
    }

    public static func readStream(_ bytes: UnsafeRawPointer, layout: AttributeLayout, count: Int) -> ContiguousArray<Bool>
    {
        ContiguousArray((0..<count).map { (bytes + layout.byteOffset + $0 * layout.byteStride).load(as: UInt8.self) != 0 })
    }
}

extension simd.simd_float2: GPUStreamElement
{
    public static var streamComponents: Int { 2 }
    public static var streamScalars: [AttributeScalar] { [.float32, .float16] }

    public static func readStream(_ bytes: UnsafeRawPointer, layout: AttributeLayout, count: Int) -> ContiguousArray<simd_float2>
    {
        ContiguousArray((0..<count).map {
            simd_float2(streamComponent(bytes, layout: layout, index: $0, component: 0),
                        streamComponent(bytes, layout: layout, index: $0, component: 1))
        })
    }
}

extension simd.simd_float3: GPUStreamElement
{
    public static var streamComponents: Int { 3 }
    public static var streamScalars: [AttributeScalar] { [.float32, .float16] }

    public static func readStream(_ bytes: UnsafeRawPointer, layout: AttributeLayout, count: Int) -> ContiguousArray<simd_float3>
    {
        ContiguousArray((0..<count).map {
            simd_float3(streamComponent(bytes, layout: layout, index: $0, component: 0),
                        streamComponent(bytes, layout: layout, index: $0, component: 1),
                        streamComponent(bytes, layout: layout, index: $0, component: 2))
        })
    }
}

extension simd.simd_float4: GPUStreamElement
{
    public static var streamComponents: Int { 4 }
    public static var streamScalars: [AttributeScalar] { [.float32, .float16] }

    public static func readStream(_ bytes: UnsafeRawPointer, layout: AttributeLayout, count: Int) -> ContiguousArray<simd_float4>
    {
        ContiguousArray((0..<count).map { streamFloat4(bytes, layout: layout, index: $0) })
    }
}

/// One float or half component of one element, as a float.
private func streamComponent(_ bytes: UnsafeRawPointer, layout: AttributeLayout, index: Int, component: Int) -> Float
{
    let address = bytes + layout.byteOffset + index * layout.byteStride + component * layout.scalar.byteSize
    if layout.scalar == .float16 { return floatFromHalf(address.loadUnaligned(as: UInt16.self)) }
    return address.loadUnaligned(as: Float.self)
}

private func streamFloat4(_ bytes: UnsafeRawPointer, layout: AttributeLayout, index: Int) -> simd_float4
{
    simd_float4(streamComponent(bytes, layout: layout, index: index, component: 0),
                streamComponent(bytes, layout: layout, index: index, component: 1),
                streamComponent(bytes, layout: layout, index: index, component: 2),
                streamComponent(bytes, layout: layout, index: index, component: 3))
}

/// IEEE half to float by bits: `Float16` isn't available on Intel Macs.
private func floatFromHalf(_ bits: UInt16) -> Float
{
    let sign = UInt32(bits & 0x8000) << 16
    let exponent = UInt32(bits >> 10) & 0x1F
    let mantissa = UInt32(bits & 0x03FF)

    switch exponent
    {
    case 0:
        // Zero or subnormal: mantissa × 2⁻²⁴.
        return Float(sign: sign == 0 ? .plus : .minus, exponent: -24, significand: Float(mantissa))
    case 0x1F:
        // Infinity or NaN.
        return Float(bitPattern: sign | 0x7F80_0000 | (mantissa << 13))
    default:
        return Float(bitPattern: sign | ((exponent + 112) << 23) | (mantissa << 13))
    }
}

public enum GPUStreamError: Error, Equatable
{
    /// The attribute's scalar or component count isn't one the element type allows.
    case layoutDoesNotMatchElement(PortType)
    /// The count could exceed the elements the attribute holds, or is negative.
    case countExceedsAttribute
}

/// A stream with its element type erased, as `PortValue` boxes it.
public struct AnyGPUStream: Equatable
{
    public let elementType: PortType
    public let attribute: PublishedAttribute
    public let count: GPUStreamCount

    /// The same stream: the same element type, the same attribute, the same count.
    public static func == (lhs: AnyGPUStream, rhs: AnyGPUStream) -> Bool
    {
        lhs.elementType == rhs.elementType && lhs.attribute === rhs.attribute && lhs.count == rhs.count
    }
}

/// A typed array on the GPU: indexed data, not time samples. It wraps a published attribute,
/// which never changes once published, so another node can bind its buffer without a copy. A
/// producer publishes a new attribute rather than writing into one it already sent.
public struct GPUStream<Element: GPUStreamElement>: PortValueRepresentable
{
    public let attribute: PublishedAttribute
    public let count: GPUStreamCount

    public init(attribute: PublishedAttribute, count: GPUStreamCount) throws
    {
        guard Element.streamScalars.contains(attribute.layout.scalar),
              attribute.layout.components == Element.streamComponents
        else { throw GPUStreamError.layoutDoesNotMatchElement(Element.portType) }

        // A GPU count is a UInt32, so its capacity must be one too.
        guard count.capacity >= 0, count.capacity <= attribute.count, count.capacity <= Int(UInt32.max)
        else { throw GPUStreamError.countExceedsAttribute }

        self.attribute = attribute
        self.count = count
    }

    /// A stream of every element `attribute` holds.
    public init(attribute: PublishedAttribute) throws
    {
        try self.init(attribute: attribute, count: .known(attribute.count))
    }

    /// The same stream: the same attribute and the same count.
    public static func == (lhs: GPUStream<Element>, rhs: GPUStream<Element>) -> Bool
    {
        lhs.attribute === rhs.attribute && lhs.count == rhs.count
    }

    public static var defaultValue: GPUStream<Element>? { nil }
    public static var portType: PortType { .Stream(elementType: Element.portType) }
    public var portType: PortType { Self.portType }

    public func toPortValue() -> PortValue
    {
        .Stream(AnyGPUStream(elementType: Element.portType, attribute: attribute, count: count))
    }

    public static func fromPortValue(_ value: PortValue) -> GPUStream<Element>?
    {
        guard case let .Stream(stream) = value, stream.elementType == Element.portType else { return nil }
        return try? GPUStream(attribute: stream.attribute, count: stream.count)
    }

    public func canConvertTo(other: PortType) -> Bool
    {
        false
    }

    public func convertTo(other: PortType) -> (any PortValueRepresentable)?
    {
        nil
    }
}

/// Any `GPUStream`, so code that only knows a stream at run time can make and read one.
public protocol GPUStreamValue: PortValueRepresentable
{
    init(attribute: PublishedAttribute, count: GPUStreamCount) throws
    var anyStream: AnyGPUStream { get }
}

extension GPUStream: GPUStreamValue
{
    public var anyStream: AnyGPUStream
    {
        AnyGPUStream(elementType: Element.portType, attribute: attribute, count: count)
    }
}

/// A stream port of any element type, read and written without boxing its value.
protocol GPUStreamPort: AnyObject
{
    /// The stream the port holds, if any.
    var currentStream: AnyGPUStream? { get }
    /// Sends `attribute` as a stream with `count`; throws when its layout isn't the port's element type.
    /// The same stream as the port holds, the same attribute and count, isn't sent again: a published
    /// attribute never changes, so downstream has nothing new to do.
    func sendStream(attribute: PublishedAttribute, count: GPUStreamCount) throws
    /// Sends no stream, unless the port already holds none.
    func clearStream()
}

extension NodePort: GPUStreamPort where Value: GPUStreamValue
{
    var currentStream: AnyGPUStream? { value?.anyStream }

    func sendStream(attribute: PublishedAttribute, count: GPUStreamCount) throws
    {
        send(try Value(attribute: attribute, count: count))
    }

    func clearStream()
    {
        send(nil)
    }
}
