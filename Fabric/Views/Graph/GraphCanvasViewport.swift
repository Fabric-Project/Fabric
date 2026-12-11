import SwiftUI

/// Where the editor canvas is looking: its scroll position, visible size and zoom, in one value.
///
/// Three coordinate spaces meet here:
/// - layout space: the canvas's fixed, unscaled frame, which is also the scroll view's content.
///   `scrollContentOffset` and `containerSize` are in this space.
/// - canvas space: the canvas content before zoom; `zoom` maps it into layout space.
/// - graph space: canvas space with its origin at the canvas center; node offsets live here.
public struct GraphCanvasViewport: Equatable, Sendable
{
    public var canvasSize: CGSize
    public var scrollContentOffset: CGPoint
    public var containerSize: CGSize
    public var zoom: GraphCanvasZoomTransform

    public init(canvasSize: CGSize,
                scrollContentOffset: CGPoint,
                containerSize: CGSize,
                zoom: GraphCanvasZoomTransform)
    {
        self.canvasSize = canvasSize
        self.scrollContentOffset = scrollContentOffset
        self.containerSize = containerSize
        self.zoom = zoom
    }

    /// The center of the visible area, in layout space; zoom commands scale around it.
    public var visibleLayoutCenter: CGPoint
    {
        CGPoint(x: scrollContentOffset.x + containerSize.width / 2,
                y: scrollContentOffset.y + containerSize.height / 2)
    }

    /// The part of the graph that is on screen, in graph space.
    public var visibleGraphRect: CGRect
    {
        let origin = self.graphPosition(forLayoutPosition: scrollContentOffset)

        return CGRect(origin: origin,
                      size: CGSize(width: containerSize.width / zoom.scale,
                                   height: containerSize.height / zoom.scale))
    }

    /// The graph point at the center of the screen.
    public var visibleGraphCenter: CGPoint
    {
        self.graphPosition(forLayoutPosition: self.visibleLayoutCenter)
    }

    public func graphPosition(forCanvasPosition canvasPosition: CGPoint) -> CGPoint
    {
        CGPoint(x: canvasPosition.x - canvasSize.width / 2,
                y: canvasPosition.y - canvasSize.height / 2)
    }

    public func canvasPosition(forGraphPosition graphPosition: CGPoint) -> CGPoint
    {
        CGPoint(x: graphPosition.x + canvasSize.width / 2,
                y: graphPosition.y + canvasSize.height / 2)
    }

    public func graphPosition(forLayoutPosition layoutPosition: CGPoint) -> CGPoint
    {
        self.graphPosition(forCanvasPosition: zoom.canvasPosition(at: layoutPosition))
    }

    /// Moves a rect of `size` centered on `graphPosition` the least distance that puts it
    /// inside the visible area; centers it on an axis where it is larger than that area.
    public func clampedIntoView(graphPosition: CGPoint, size: CGSize) -> CGPoint
    {
        let visibleRect = self.visibleGraphRect

        return CGPoint(x: Self.clamped(graphPosition.x,
                                       halfLength: size.width / 2,
                                       lowerBound: visibleRect.minX,
                                       upperBound: visibleRect.maxX),
                       y: Self.clamped(graphPosition.y,
                                       halfLength: size.height / 2,
                                       lowerBound: visibleRect.minY,
                                       upperBound: visibleRect.maxY))
    }

    private static func clamped(_ center: CGFloat, halfLength: CGFloat, lowerBound: CGFloat, upperBound: CGFloat) -> CGFloat
    {
        let lowestCenter = lowerBound + halfLength
        let highestCenter = upperBound - halfLength

        guard lowestCenter <= highestCenter else { return (lowerBound + upperBound) / 2 }

        return min(max(center, lowestCenter), highestCenter)
    }
}
