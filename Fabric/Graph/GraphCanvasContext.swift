//
//  GraphCanvasContext.swift
//  Fabric
//
//  Created by Claude on 3/26/26.
//

import SwiftUI

struct GraphConnectionPair: Identifiable
{
    struct ID: Hashable
    {
        let outletID: UUID
        let inletID: UUID
    }

    let outlet: Port
    let inlet: Port
    let connection: Connection

    var id: ID
    {
        ID(outletID: outlet.id, inletID: inlet.id)
    }
}

/// Owns all editor session state for a node canvas: subgraph navigation,
/// the viewport, drag preview, port hit-testing, selection tracking,
/// and placement of interactively added nodes.
///
/// Views should depend on this single object rather than reaching into
/// `Graph` for UI concerns. `Graph` remains a pure document model.
@Observable
public class GraphCanvasContext
{
    // MARK: - Navigation

    public let rootGraph: Graph
    public private(set) var entries: [SubgraphNode] = []

    /// The graph currently being displayed and edited.
    public var currentGraph: Graph
    {
        entries.last?.subGraph ?? rootGraph
    }
    
    // MARK: - Canvas Interaction State

    /// Backing store for `viewport`. Read it directly only where a view must not
    /// subscribe to viewport changes, such as port positions drawn by connection views.
    @ObservationIgnored private var storedViewport = GraphCanvasViewport(canvasSize: .zero,
                                                                         scrollContentOffset: .zero,
                                                                         containerSize: .zero,
                                                                         zoom: GraphCanvasZoomTransform())

    /// Where the canvas is looking: scroll position, visible size, zoom and canvas size.
    ///
    /// Views that read it update when the zoom changes. Scrolling updates it without
    /// notifying observers, as it changes on every frame of a scroll; a view that must
    /// follow live scrolling reads the scroll geometry itself.
    public var viewport: GraphCanvasViewport
    {
        get
        {
            access(keyPath: \.viewport)
            return storedViewport
        }
        set
        {
            withMutation(keyPath: \.viewport) { storedViewport = newValue }
        }
    }

    /// Records the scroll view's position without notifying observers; see `viewport`.
    public func updateScroll(contentOffset: CGPoint, containerSize: CGSize)
    {
        storedViewport.scrollContentOffset = contentOffset
        storedViewport.containerSize = containerSize
    }

    /// Records the canvas's fixed size without notifying observers, so a view can call it
    /// from its init; the size is set once, before anything draws from it.
    public func setCanvasSize(_ canvasSize: CGSize)
    {
        storedViewport.canvasSize = canvasSize
    }

    public func setZoom(_ zoom: GraphCanvasZoomTransform)
    {
        self.viewport.zoom = zoom
    }

    /// Port currently being dragged (for preview line rendering).
    var dragPreviewSourcePortID: UUID? = nil

    /// Current endpoint of the drag preview line.
    var dragPreviewTargetPosition: CGPoint? = nil

    @ObservationIgnored private let titleHeight: CGFloat = 30
    @ObservationIgnored private let portVStackSpacing: CGFloat = 10
    @ObservationIgnored private let portRowHeight: CGFloat = 15
    @ObservationIgnored private let outletTopSpacerHeight: CGFloat = 25
    @ObservationIgnored private var cachedConnectionGraphID: UUID?
    @ObservationIgnored private var cachedConnectionRevision: Int = 0
    @ObservationIgnored private var cachedConnectionNodeCount: Int = 0
    @ObservationIgnored private var cachedConnectionPairs: [GraphConnectionPair] = []

    func connectionPairs(for graph: Graph) -> [GraphConnectionPair]
    {
        if cachedConnectionGraphID == graph.id,
           cachedConnectionRevision == graph.connectionRevision,
           cachedConnectionNodeCount == graph.nodes.count
        {
            return cachedConnectionPairs
        }

        cachedConnectionPairs = graph.connections.compactMap { connection in
            guard let outlet = graph.nodePort(forID: connection.outletPortID),
                  let inlet = graph.nodePort(forID: connection.inletPortID)
            else { return nil }

            return GraphConnectionPair(outlet: outlet, inlet: inlet, connection: connection)
        }
        cachedConnectionGraphID = graph.id
        cachedConnectionRevision = graph.connectionRevision
        cachedConnectionNodeCount = graph.nodes.count

        return cachedConnectionPairs
    }

    public func graphPosition(for port: Port) -> CGPoint?
    {
        guard let node = port.node else { return nil }

        return self.graphPosition(for: port, nodeOffset: node.offset, nodeSize: node.nodeSize)
    }

    public func graphPosition(for port: Port, nodeOffset: CGSize, nodeSize: CGSize) -> CGPoint?
    {
        guard let node = port.node else { return nil }

        let xOffset: CGFloat
        let yFromTop: CGFloat
        let sameKindPorts = node.ports.filter { $0.kind == port.kind }
        let portIndex = sameKindPorts.firstIndex(where: { $0.id == port.id }) ?? 0

        switch port.kind
        {
        case .Inlet:
            xOffset = -nodeSize.width / 2
            yFromTop = outletTopSpacerHeight + portVStackSpacing + CGFloat(portIndex) * (portRowHeight + portVStackSpacing) +  portRowHeight / 2

        case .Outlet:
            xOffset = nodeSize.width / 2
            yFromTop = outletTopSpacerHeight + portVStackSpacing + CGFloat(portIndex) * (portRowHeight + portVStackSpacing) + portRowHeight / 2
        }

        return CGPoint(x: nodeOffset.width + xOffset,
                       y: nodeOffset.height + yFromTop - nodeSize.height / 2)
    }

    public func canvasPosition(for port: Port) -> CGPoint?
    {
        guard let graphPosition = self.graphPosition(for: port) else { return nil }

        return self.canvasPosition(forGraphPosition: graphPosition)
    }

    public func canvasPosition(for port: Port, nodeOffset: CGSize, nodeSize: CGSize) -> CGPoint?
    {
        guard let graphPosition = self.graphPosition(for: port, nodeOffset: nodeOffset, nodeSize: nodeSize) else { return nil }

        return self.canvasPosition(forGraphPosition: graphPosition)
    }

    private func canvasPosition(forGraphPosition graphPosition: CGPoint) -> CGPoint
    {
        return storedViewport.canvasPosition(forGraphPosition: graphPosition)
    }

    public func nearestPortID(to graphPosition: CGPoint, maximumDistance: CGFloat = 25) -> UUID?
    {
        var closestPort: (id: UUID, distance: CGFloat)? = nil

        for node in currentGraph.nodes
        {
            for port in node.ports
            {
                guard let portPosition = self.canvasPosition(for: port) else { continue }

                let distance = hypot(graphPosition.x - portPosition.x, graphPosition.y - portPosition.y)
                guard distance < maximumDistance else { continue }

                if let currentClosest = closestPort
                {
                    if distance < currentClosest.distance
                    {
                        closestPort = (id: port.id, distance: distance)
                    }
                }
                else
                {
                    closestPort = (id: port.id, distance: distance)
                }
            }
        }

        return closestPort?.id
    }

    // MARK: - Interactive Placement

    /// How far a node added beside the selection sits from it: right and below.
    @ObservationIgnored private let placementStep = CGSize(width: 20, height: 20)

    // MARK: - Init

    public init(rootGraph: Graph)
    {
        self.rootGraph = rootGraph
    }
    
    public func enter(_ node: SubgraphNode)
    {
        entries.append(node)
        syncUndoManager()
    }

    public func pop()
    {
        guard !entries.isEmpty else { return }
        entries.removeLast()
        syncUndoManager()
    }

    public func popTo(_ node: SubgraphNode)
    {
        guard let index = entries.firstIndex(where: { $0.id == node.id }) else { return }
        entries = Array(entries.prefix(through: index))
        syncUndoManager()
    }

    public func popToRoot()
    {
        entries.removeAll()
        syncUndoManager()
    }

    // MARK: - Interactive Node Addition

    /// Adds a node made by user interaction to the graph being edited, and selects it.
    /// It lands one step right and below the selected node, or at the center of the
    /// view when nothing is selected, moved as needed to be fully visible. Each add
    /// selects the new node, so rapid adds cascade from one another.
    public func addNode(_ node: Node)
    {
        let graph = self.currentGraph
        let center = self.viewport.clampedIntoView(graphPosition: self.placementCenter(in: graph),
                                                   size: node.nodeSize)
        node.offset = CGSize(width: center.x, height: center.y)

        graph.addNode(node)
        graph.selectNode(node: node, expandSelection: false)
    }

#if os(macOS)
    /// Pastes the pasteboard's nodes into the graph being edited, placed as one group
    /// by the same rule as `addNode(_:)`, keeping their layout relative to one another.
    /// The pasted nodes come out selected.
    public func pasteNodes()
    {
        let graph = self.currentGraph
        // The paste selects its nodes, so take the placement from the selection before it.
        let center = self.placementCenter(in: graph)

        let pastedNodes = graph.pasteNodesFromPasteboard()
        guard let bounds = Self.bounds(of: pastedNodes) else { return }

        let groupCenter = self.viewport.clampedIntoView(graphPosition: center, size: bounds.size)
        let shift = CGSize(width: groupCenter.x - bounds.midX,
                           height: groupCenter.y - bounds.midY)

        for node in pastedNodes
        {
            node.offset = node.offset + shift
        }
    }
#endif

    /// The graph point a new node or group is centered on, before it is clamped into view.
    private func placementCenter(in graph: Graph) -> CGPoint
    {
        let selectedNodes = graph.selectedNodes
        let anchorNode = selectedNodes.first { $0.id == graph.lastNode?.id } ?? selectedNodes.first

        guard let anchorNode else { return self.viewport.visibleGraphCenter }

        return CGPoint(x: anchorNode.offset.width + placementStep.width,
                       y: anchorNode.offset.height + placementStep.height)
    }

    /// The graph-space rect the nodes cover; a node's offset is its center.
    private static func bounds(of nodes: [Node]) -> CGRect?
    {
        let rects = nodes.map { node in
            CGRect(x: node.offset.width - node.nodeSize.width / 2,
                   y: node.offset.height - node.nodeSize.height / 2,
                   width: node.nodeSize.width,
                   height: node.nodeSize.height)
        }

        guard let first = rects.first else { return nil }

        return rects.dropFirst().reduce(first) { $0.union($1) }
    }

    // MARK: - Private

    /// Propagate the undo manager to the active subgraph so undo works at any nesting level.
    private func syncUndoManager()
    {
        if let active = entries.last?.subGraph, let undoManager = rootGraph.undoManager
        {
            active.undoManager = undoManager
        }
    }
}
