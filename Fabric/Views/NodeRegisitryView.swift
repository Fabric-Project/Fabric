//
//  NodeRegisitryView.swift
//  Fabric
//
//  Created by Anton Marini on 4/27/25.
//

import SwiftUI
import Satin

public struct NodeRegisitryView: View {

    public let graphRenderer: GraphRenderer
    public let editingContext: GraphCanvasContext
    private let nodeHelp: NodeHelpContext

    /// The editor-wide focus state. The search field binds to `.registrySearch`
    /// and the list to `.registryList`, so "search focused" is read from real
    /// focus rather than a locally-shadowed Bool.
    private let focus: FocusState<FabricEditorFocusTarget?>.Binding

    @State private var searchString:String = ""
    @State private var selection = Set<UUID>()
    @State private var headerSelection: Node.NodeTypeGroups = .All
    @State private var typeSelection: Node.NodeType? = .Object(objectType: .Mesh)

    private var isSearchFocused: Bool { self.focus.wrappedValue == .registrySearch }

    private var isRegistryFocused: Bool { self.isSearchFocused || self.focus.wrappedValue == .registryList }


    @State private var filteredNodesForTypes: [Node.NodeType:[NodeClassWrapper]] = [:]
    @State private var filteredNodes: [NodeClassWrapper] = []

    /// Flat ordered list of currently visible nodes, respecting header filter and search.
    ///
    /// SwiftUI's List handles arrow-key navigation internally, but only when the List itself
    /// holds keyboard focus. Our UX requires the search field to retain focus for typing while
    /// arrow keys simultaneously navigate the list. List exposes no API to drive selection
    /// externally (no moveSelectionDown(), no ordered-item query, no "select first" command),
    /// and it silently retains stale UUIDs in the selection binding when items leave the data
    /// source. This property bridges that gap — it gives us the ordered item list needed by
    /// selectFirstNode(), moveSelection(by:), selection reconciliation after filtering,
    /// and the "No Results Found" overlay (via numNodesToShow / haveNodesToShow).
    /// When the List has focus (e.g. after a click), its native keyboard handling takes over
    /// and these helpers are bypassed via the isSearchFocused guard.

    private var numNodesToShow: Int { self.filteredNodes.count }

    private var haveNodesToShow: Bool { self.numNodesToShow > 0 }

    public init(graphRenderer:GraphRenderer, editingContext: GraphCanvasContext, nodeHelp: NodeHelpContext, focus: FocusState<FabricEditorFocusTarget?>.Binding) {
        self.graphRenderer = graphRenderer
        self.editingContext = editingContext
        self.nodeHelp = nodeHelp
        self.focus = focus
    }
    
    public var body: some View
    {
        let nodeTypes = self.headerSelection.nodeTypes()
        
        VStack(spacing: 0)
        {
            self.headerBar()

            ScrollViewReader { listProxy in
                List(selection:$selection)
                {
                    ForEach(nodeTypes, id: \.self) { nodeType in

                        if let filteredNodesForType:[NodeClassWrapper] = self.filteredNodesForTypes[nodeType],
                           filteredNodesForType.isEmpty == false
                        {
                            Section(header: Text("\(nodeType)")) {
                                ForEach(filteredNodesForType) { node in
                                    // One line per row, so a row never changes
                                    // height: the node's description is the
                                    // inspector's Help tab.
                                    HStack
                                    {
                                        Text(node.nodeName)
                                            .font( .system(size: 11) )

                                        if node.isThirdParty
                                        {
                                            Spacer()

                                            Image(systemName: "puzzlepiece.extension")
                                                .foregroundStyle(.secondary)
                                                .help(PluginLoader.shared.loadedPlugins[node.pluginBundleID]?.displayName ?? node.pluginBundleID)
                                        }
                                    }
                                    .tag(node.id)
                                    .id(node.id)
                                    .draggable(NodeRegistryDragData(wrapperID: node.id))
                                }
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
                    .opacity( self.haveNodesToShow ? 0.0 : 1.0 )
                }
                .onChange(of: self.selection) { _, newSelection in
                    if let id = newSelection.first
                    {
                        withAnimation {
                            listProxy.scrollTo(id)
                        }
                    }

                    self.showSelectionHelp()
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
        // Coming back to the registry without changing its selection still
        // makes its selection the help's subject again.
        .onChange(of: self.isRegistryFocused) { _, focused in
            if focused
            {
                self.showSelectionHelp()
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
        VStack(spacing:0) {
            
            IconTabBar
            {
                ForEach(Node.NodeTypeGroups.allCases, id: \.self) { nodeGroup in
                    
                    IconTabButton(nodeGroup.rawValue,
                                  systemImage: nodeGroup.imageName(),
                                  isSelected: nodeGroup == headerSelection) {
                        self.headerSelection = nodeGroup
                        self.focus.wrappedValue = .registrySearch
                    }
                }
            }
            
            SecondaryIconTabBar
            {
                    ForEach(self.headerSelection.nodeTypes(), id: \.self) { nodeType in
                        
                        IconTabButton(nodeType.description,
                                      systemImage: nodeType.imageName(),
                                      isSelected: false) {
                        }
                    }
                
            }
        }
    }

    /// Hands the selected registry entry to the inspector's Help tab. With
    /// several selected, the first visible one is described.
    private func showSelectionHelp()
    {
        let selectedNode = self.filteredNodes.first { self.selection.contains($0.id) }
        self.nodeHelp.showRegistryEntry(selectedNode)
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
        let filterResults = self.headerSelection.nodeTypes().map { t in (t, self.filteredNodes(forType: t)) }
        
        self.filteredNodesForTypes = Dictionary(uniqueKeysWithValues:filterResults )
        
        self.filteredNodes = filterResults.flatMap { $0.1 }

        // This would be nice but dictionary is unordered :(
//        self.filteredNodes = self.filteredNodesForTypes.values.flatMap( { $0} ).compactMap( { $0 } )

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
        if let first = self.filteredNodes.first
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

    func filteredNodes(forType nodeType:Node.NodeType) -> [NodeClassWrapper]
    {
        let availableNodes:[NodeClassWrapper] = (try? NodeRegistry.shared.availableNodes) ?? []
        let nodesForType:[NodeClassWrapper] = availableNodes.filter( { $0.nodeType == nodeType })
        return  self.searchString.isEmpty ? nodesForType : nodesForType.filter {  $0.nodeName.localizedStandardContains(self.searchString) }
    }
}
