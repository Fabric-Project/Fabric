import Metal
import simd

/// The most elements a node makes from a Count input. The Count field holds all of Int32 on every
/// device, so a document keeps the count it was saved with. When the node runs, the count is held to
/// what one buffer on this device holds (`MTLDevice.maxBufferLength` over the element's stride) and
/// to Int32 (GPU indices are 32-bit), with a warning when that is fewer than asked for. Memory past
/// one buffer, or past what the machine has, is the user's to judge.
struct StreamElementCount
{
    /// The top of every Count field's range.
    static let fieldMaximum = Int(Int32.max)

    /// The stride a node that carries any numeric type, boxed, holds its count to: a 4×4 matrix's,
    /// the largest of them, so no numeric type can pass a buffer.
    static let largestNumericStride = MemoryLayout<simd_float4x4>.stride

    /// The warning from the last count held, if it was held.
    private(set) var status: NodeStatus?

    /// The most elements of `stride` bytes one buffer on `device` holds, and never past Int32.
    static func maximum(stride: Int, device: MTLDevice) -> Int
    {
        min(fieldMaximum, device.maxBufferLength / max(stride, 1))
    }

    /// `requested`, never below zero, held to `maximum(stride:device:)`. Keeps a warning when it was
    /// held, and asks `node` to show it, or to drop the last one, when that changes.
    mutating func capped(_ requested: Int, stride: Int, device: MTLDevice, node: Node) -> Int
    {
        let maximum = Self.maximum(stride: stride, device: device)
        let count = min(max(requested, 0), maximum)
        report(count < requested ? "Making \(count) of \(requested) elements, the most one buffer on this device holds" : nil, to: node)
        return count
    }

    /// A grid of `columns` × `rows`, each never below zero, held so the whole grid fits
    /// `maximum(stride:device:)`: Rows give way first, then Columns when one row is already too many.
    /// Warns as `capped` does.
    mutating func cappedGrid(columns requestedColumns: Int, rows requestedRows: Int, stride: Int, device: MTLDevice,
                             node: Node) -> (columns: Int, rows: Int)
    {
        let maximum = Self.maximum(stride: stride, device: device)
        let columns = min(max(requestedColumns, 0), maximum)
        let rows = columns == 0 ? max(requestedRows, 0) : min(max(requestedRows, 0), maximum / columns)
        let held = columns < requestedColumns || rows < requestedRows
        report(held ? "Making \(columns) × \(rows) of \(requestedColumns) × \(requestedRows), the most one buffer on this device holds" : nil,
               to: node)
        return (columns, rows)
    }

    /// Keeps `warning` as the status, and asks `node` to show it when it changed.
    private mutating func report(_ warning: String?, to node: Node)
    {
        let newStatus = warning.map { NodeStatus.warning($0) }
        guard newStatus != status else { return }
        status = newStatus
        node.invalidatePresentation()
    }
}
