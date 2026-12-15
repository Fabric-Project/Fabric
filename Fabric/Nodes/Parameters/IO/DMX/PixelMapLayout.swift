//
//  PixelMapLayout.swift
//  Fabric
//
//  Where Pixel Map samples (one point per light, in wiring order) and how a
//  sampled colour becomes DMX channels.
//

import Foundation
import simd

public struct PixelMapLayout: Equatable, Sendable
{
    enum Shape: String, CaseIterable { case line = "Line", grid = "Grid" }
    enum Wiring: String, CaseIterable
    {
        case rows = "Rows", rowsSnake = "Rows Snake", columns = "Columns", columnsSnake = "Columns Snake"
    }

    static let maximumPoints = 8192

    var shape: Shape
    var pixelCount: Int
    var start: simd_float2
    var end: simd_float2
    var columns: Int
    var rows: Int
    var wiring: Wiring

    /// Canonical UV (0–1, top left) of every light, in the order they are wired.
    func points() -> [simd_float2]
    {
        switch self.shape
        {
        case .line:
            let count = min(max(self.pixelCount, 1), Self.maximumPoints)
            guard count > 1 else { return [self.start] }
            return (0..<count).map { index in
                simd_mix(self.start, self.end, simd_float2(repeating: Float(index) / Float(count - 1)))
            }

        case .grid:
            let columnCount = max(self.columns, 1)
            let rowCount = max(min(self.rows, Self.maximumPoints / columnCount), 1)
            func cellCentre(column: Int, row: Int) -> simd_float2
            {
                simd_float2((Float(column) + 0.5) / Float(columnCount), (Float(row) + 0.5) / Float(rowCount))
            }

            var points = [simd_float2]()
            points.reserveCapacity(columnCount * rowCount)
            switch self.wiring
            {
            case .rows, .rowsSnake:
                for row in 0..<rowCount
                {
                    let reversed = self.wiring == .rowsSnake && row % 2 == 1
                    for step in 0..<columnCount
                    {
                        points.append(cellCentre(column: reversed ? columnCount - 1 - step : step, row: row))
                    }
                }
            case .columns, .columnsSnake:
                for column in 0..<columnCount
                {
                    let reversed = self.wiring == .columnsSnake && column % 2 == 1
                    for step in 0..<rowCount
                    {
                        points.append(cellCentre(column: column, row: reversed ? rowCount - 1 - step : step))
                    }
                }
            }
            return points
        }
    }
}

/// Channel layout of one light.
public enum PixelColorOrder: String, CaseIterable, Sendable
{
    case rgb = "RGB", rbg = "RBG", grb = "GRB", gbr = "GBR", brg = "BRG", bgr = "BGR"
    case rgbw = "RGBW", grbw = "GRBW", dimmer = "Dimmer"

    var channelsPerPixel: Int
    {
        switch self
        {
        case .rgbw, .grbw: return 4
        case .dimmer: return 1
        default: return 3
        }
    }

    /// Appends one light's channels (0…1) for an already gamma-corrected colour.
    func append(_ color: simd_float3, to channels: inout ContiguousArray<Float>)
    {
        let red = color.x, green = color.y, blue = color.z
        // Appended one by one: an array literal here would allocate per light.
        func appendThree(_ first: Float, _ second: Float, _ third: Float)
        {
            channels.append(first)
            channels.append(second)
            channels.append(third)
        }
        switch self
        {
        case .rgb: appendThree(red, green, blue)
        case .rbg: appendThree(red, blue, green)
        case .grb: appendThree(green, red, blue)
        case .gbr: appendThree(green, blue, red)
        case .brg: appendThree(blue, red, green)
        case .bgr: appendThree(blue, green, red)
        case .rgbw, .grbw:
            // White takes the part all three share; the colours keep the rest.
            let white = min(red, green, blue)
            if self == .rgbw { appendThree(red - white, green - white, blue - white) }
            else { appendThree(green - white, red - white, blue - white) }
            channels.append(white)
        case .dimmer:
            channels.append(0.2126 * red + 0.7152 * green + 0.0722 * blue)
        }
    }
}
