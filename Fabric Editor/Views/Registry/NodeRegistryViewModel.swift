//
//  NodeRegistryViewModel.swift
//  Fabric Editor
//

import Foundation
import Fabric

/// The node registry sidebar's state: the category, its toggles, the search,
/// the sections they produce, and the list's selection.
///
/// SwiftUI's List handles arrow-key navigation internally, but only when the
/// List itself holds keyboard focus. The sidebar's search field keeps focus
/// for typing while arrow keys move through the list, and List exposes no API
/// to drive its selection (no moveSelectionDown(), no ordered-item query, no
/// "select first"), and it keeps stale UUIDs in the selection binding when
/// items leave the data source. `visibleNodes` bridges that gap: the ordered
/// list `selectFirstNode()`, `moveSelection(by:)` and selection reconciliation
/// need, and what the "No Results Found" overlay reads.
@MainActor @Observable final class NodeRegistryViewModel
{
    private(set) var category: RegistryCategory = .all
    private(set) var availableToggles: [RegistryToggle] = []
    /// The one toggle that is on, or nil when the whole category shows.
    private(set) var enabledToggle: RegistryToggle?

    var searchString: String = ""
    {
        didSet
        {
            if self.searchString != oldValue
            {
                self.updateSectionsAndSelection()
            }
        }
    }

    var selection: Set<UUID> = []

    private(set) var sections: [NodeSection] = []

    /// Every node the sections show, in list order.
    private(set) var visibleNodes: [NodeClassWrapper] = []

    var hasVisibleNodes: Bool { !self.visibleNodes.isEmpty }

    /// Every node in the registry, whatever the category, toggle or search.
    private(set) var totalNodeCount: Int = 0

    /// Whether the list shows fewer than every node: a category other than
    /// All, a toggle, or a search narrows it.
    var isFiltered: Bool
    {
        self.category != .all || self.enabledToggle != nil || !self.searchString.isEmpty
    }

    @ObservationIgnored private var availableNodes: [NodeClassWrapper] = []

    init() { }

    // MARK: - Category and toggles

    /// Shows the category with no toggle on. Choosing the current category
    /// again turns its toggle off.
    func selectCategory(_ newCategory: RegistryCategory)
    {
        if newCategory != self.category
        {
            self.category = newCategory
            self.availableToggles = newCategory.toggles(for: self.availableNodes)
        }

        self.enabledToggle = nil
        self.updateSectionsAndSelection()
    }

    func isToggleEnabled(_ toggle: RegistryToggle) -> Bool
    {
        self.enabledToggle == toggle
    }

    /// Turns the toggle on, and any other off; turns it off when it is on.
    func toggle(_ toggle: RegistryToggle)
    {
        self.enabledToggle = (self.enabledToggle == toggle) ? nil : toggle

        self.updateSectionsAndSelection()
    }

    // MARK: - Sections

    /// Reads the registry and builds the sections, leaving the selection alone.
    func loadAvailableNodes()
    {
        self.availableNodes = (try? NodeRegistry.shared.availableNodes) ?? []
        self.totalNodeCount = self.availableNodes.count
        self.availableToggles = self.category.toggles(for: self.availableNodes)
        self.updateSections()
    }

    private func updateSectionsAndSelection()
    {
        self.updateSections()

        let visibleNodeIDs = Set(self.visibleNodes.map(\.id))
        self.selection.formIntersection(visibleNodeIDs)

        if self.selection.isEmpty
        {
            self.selectFirstNode()
        }
    }

    private func updateSections()
    {
        let shownNodes = self.availableNodes.filter(self.shows)
        let shownNodesByType = Dictionary(grouping: shownNodes, by: \.nodeType)

        self.sections = self.category.nodeTypes.compactMap { nodeType in
            guard let nodes = shownNodesByType[nodeType] else { return nil }
            return NodeSection(nodeType: nodeType, nodes: nodes)
        }

        self.visibleNodes = self.sections.flatMap(\.nodes)
    }

    /// A node shows when its category lists it, it matches the toggle that is
    /// on (if one is), and its name matches the search.
    private func shows(_ nodeWrapper: NodeClassWrapper) -> Bool
    {
        guard self.category.includes(nodeWrapper) else { return false }

        if let enabledToggle = self.enabledToggle,
           !enabledToggle.matches(nodeWrapper)
        {
            return false
        }

        return self.searchString.isEmpty || nodeWrapper.nodeName.localizedStandardContains(self.searchString)
    }

    // MARK: - Selection

    /// The selected nodes, in list order.
    var selectedNodes: [NodeClassWrapper]
    {
        self.visibleNodes.filter { self.selection.contains($0.id) }
    }

    /// Makes a node of each selected entry and adds it to the graph being
    /// edited, laid out beside the canvas's current view.
    func addSelectedNodes(graphRenderer: GraphRenderer, editingContext: GraphCanvasContext)
    {
        for nodeWrapper in self.selectedNodes
        {
            do
            {
                let node = try nodeWrapper.initializeNode(context: graphRenderer.context)

                try editingContext.layoutNode(node)

                editingContext.currentGraph.addNode(node)
            }
            catch
            {
                print("Unable to add node:\(nodeWrapper)")
            }
        }
    }

    func selectFirstNode()
    {
        if let first = self.visibleNodes.first
        {
            self.selection = [first.id]
        }
        else
        {
            self.selection.removeAll()
        }
    }

    func moveSelection(by offset: Int)
    {
        let nodes = self.visibleNodes
        guard !nodes.isEmpty else { return }

        let currentID = self.selection.first
        let currentIndex = currentID.flatMap { id in nodes.firstIndex(where: { $0.id == id }) }
        let newIndex: Int

        if let currentIndex
        {
            newIndex = min(max(currentIndex + offset, 0), nodes.count - 1)
        }
        else
        {
            newIndex = 0
        }

        self.selection = [nodes[newIndex].id]
    }
}
