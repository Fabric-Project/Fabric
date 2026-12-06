//
//  NodeRegistryView.swift
//  Fabric
//
//  Created by Anton Marini on 4/27/25.
//

import SwiftUI
import Satin

public struct NodeRegistryView: View {

    public let graphRenderer: GraphRenderer
    public let editingContext: GraphCanvasContext

    /// The editor-wide focus state. The search field binds to `.registrySearch`
    /// and the list to `.registryList`, so "search focused" is read from real
    /// focus rather than a locally-shadowed Bool.
    private let focus: FocusState<FabricEditorFocusTarget?>.Binding

    @State private var searchString:String = ""
    @State private var selection = Set<UUID>()
    @State private var headerSelection: Node.NodeTypeGroups = .All

    private var isSearchFocused: Bool { self.focus.wrappedValue == .registrySearch }


    @State private var filteredSections: [NodeBrowserSection] = []

    /// Keep manual keyboard navigation and selection reconciliation in the same
    /// order as the visible list while the search field holds focus.
    private var filteredNodes: [NodeClassWrapper] { self.filteredSections.flatMap(\.nodes) }

    public init(graphRenderer:GraphRenderer, editingContext: GraphCanvasContext, focus: FocusState<FabricEditorFocusTarget?>.Binding) {
        self.graphRenderer = graphRenderer
        self.editingContext = editingContext
        self.focus = focus
    }
    
    public var body: some View
    {
        VStack(spacing: 0)
        {
            Divider()
            
            Spacer()

            self.headerBar()

            Spacer()

            Divider()

            ScrollViewReader { listProxy in
                List(selection:$selection)
                {
                    ForEach(self.filteredSections) { section in
                        Section(header: Text(section.title)) {
                            ForEach(section.nodes) { node in
                                VStack(alignment: .leading, spacing: 4)
                                {
                                    Text(node.nodeName)
                                        .font( .system(size: 11) )

                                    if self.selection.contains(node.id)
                                    {
                                        Text(node.nodeDescription)
                                            .font( .system(size: 10) )
                                            .foregroundStyle(.secondary)
                                            .lineLimit(nil)
                                    }
                                }
                                .tag(node.id)
                                .id(node.id)
                                .draggable(NodeRegistryDragData(wrapperID: node.id))
                            }
                        }
                    }
                }
                .focused(focus, equals: .registryList)
                .onAppear()
                {
                    self.updateFilteredNodes()
                }
            
                // Below replaces the onTap action that was on the list item
                // This affords double click to add / return to add
                // * Single click to select
                // * Multi Select
                // * Type to select
                // * Arrow navigation
                // Weird that its a context menu filter! But whatever.
                // This fixes #114 - Anton
                .contextMenu(forSelectionType: UUID.self)
                { items in

                    // No context menu ever
                    EmptyView()

                } primaryAction: { _ in
                    self.addSelectedNodes()
                }
                .overlay
                {
                    VStack(spacing:0)
                    {
                        Spacer()

                        Text("No Results Found")
                            .font( .headline)
                            .foregroundStyle(.secondary)

                        Spacer()
                    }
                    .opacity(self.filteredSections.isEmpty ? 1.0 : 0.0)
                }
                .onChange(of: self.selection) { _, newSelection in
                    if let id = newSelection.first
                    {
                        withAnimation {
                            listProxy.scrollTo(id)
                        }
                    }
                }
            }
            
//            Divider()
//            
//            Spacer()
        }
        .searchable(text: $searchString, placement: .sidebar)
        .searchFocused(focus, equals: .registrySearch)
        .searchPresentationToolbarBehavior(.avoidHidingContent)
        .onChange(of: self.searchString) { _, _ in
            self.updateFilteredNodesAndSelection()
        }
        .onChange(of: self.headerSelection) { _, _ in
            self.updateFilteredNodesAndSelection()
        }
        .onChange(of: self.isSearchFocused) { _, focused in
            if focused, self.selection.isEmpty
            {
                self.selectFirstNode()
            }
        }
        // Manual key handling for search-focused mode. When the List has focus these return
        // .ignored, letting the List's native arrow navigation and primaryAction take over.
        .onKeyPress(.upArrow) {
            guard self.isSearchFocused else { return .ignored }
            self.moveSelection(by: -1)
            return .handled
        }
        .onKeyPress(.downArrow) {
            guard self.isSearchFocused else { return .ignored }
            self.moveSelection(by: 1)
            return .handled
        }
        .onKeyPress(.return) {
            guard self.isSearchFocused, !self.selection.isEmpty else { return .ignored }
            self.addSelectedNodes()
            return .handled
        }
    }
    
    @ViewBuilder private func headerBar() -> some View
    {
        HStack
        {
            Spacer()
            
            ForEach(Node.NodeTypeGroups.allCases, id: \.self) { nodeGroup in
                
                Button(nodeGroup.rawValue, systemImage: nodeGroup.imageName()) {
                    self.headerSelection = nodeGroup
                    self.focus.wrappedValue = .registrySearch
                }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.plain)
                    .foregroundStyle( nodeGroup == headerSelection ? Color.accentColor : Color.secondary.opacity(0.5))
                    .tag(nodeGroup)
                    .help(nodeGroup.rawValue)
            }
            
            Spacer()
        }
    }
    
    private func updateFilteredNodesAndSelection()
    {
        self.updateFilteredNodes()

        let visibleNodeIDs = Set(self.filteredNodes.map(\.id))
        self.selection.formIntersection(visibleNodeIDs)

        if self.selection.isEmpty
        {
            self.selectFirstNode()
        }
    }

    private func updateFilteredNodes()
    {
        guard let registry = try? NodeRegistry.shared else
        {
            self.filteredSections = []
            return
        }

        self.filteredSections = NodeBrowserSection.filteredSections(
            from: registry.availableNodes,
            pluginSectionNames: registry.nodeBrowserPluginSectionNames,
            typeGroup: self.headerSelection,
            search: self.searchString
        )
    }
    
    private func addSelectedNodes()
    {
        for nodeID in self.selection
        {
            if let nodeWrapper = try? NodeRegistry.shared.availableNodes.first(where: { $0.id == nodeID })
            {
                 do
                 {
                     let node = try nodeWrapper.initializeNode(context: self.graphRenderer.context)
                     
                     try self.editingContext.layoutNode(node)

                     self.editingContext.currentGraph.addNode(node)
                 }
                 catch
                 {
                     print("Unable to add node:\(nodeWrapper)")
                 }
            }
        }
        // Hand keyboard focus to the canvas so the freshly added node can be
        // arrow-key navigated immediately.
        self.focus.wrappedValue = .canvas
    }

    private func selectFirstNode()
    {
        if let first = self.filteredSections.first?.nodes.first
        {
            self.selection = [first.id]
        }
        else
        {
            self.selection.removeAll()
        }
    }

    private func moveSelection(by offset: Int)
    {
        let nodes = self.filteredNodes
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

@available(*, deprecated, renamed: "NodeRegistryView")
public typealias NodeRegisitryView = NodeRegistryView
