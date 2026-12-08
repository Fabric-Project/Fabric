/// The most elements a node makes from a Count input. A typed count past it would allocate past what
/// a frame can hold, so it is held here rather than in the field.
enum StreamElementCount
{
    static let maximum = 16_777_216

    static func clamped(_ value: Int) -> Int
    {
        min(max(value, 0), maximum)
    }
}
