//
//  NodeRegisitryView.swift
//  Fabric Editor
//
//  Created by Anton Marini on 4/27/25.
//

import SwiftUI
import Fabric

struct NodeRegisitryView: View {

    let graphRenderer: GraphRenderer
    let editingContext: GraphCanvasContext
    private let nodeHelp: NodeHelpContext

    /// The editor-wide focus state. The search field binds to `.registrySearch`
    /// and the list to `.registryList`, so "search focused" is read from real
    /// focus rather than a locally-shadowed Bool.
    private let focus: FocusState<FabricEditorFocusTarget?>.Binding

    /// Category, toggles, search, sections and selection. See
    /// `NodeRegistryViewModel` for why the list's selection is driven from here.
    @State private var viewModel = NodeRegistryViewModel()

    private var isSearchFocused: Bool { self.focus.wrappedValue == .registrySearch }

    private var isRegistryFocused: Bool { self.isSearchFocused || self.focus.wrappedValue == .registryList }

    init(graphRenderer:GraphRenderer, editingContext: GraphCanvasContext, nodeHelp: NodeHelpContext, focus: FocusState<FabricEditorFocusTarget?>.Binding) {
        self.graphRenderer = graphRenderer
        self.editingContext = editingContext
        self.nodeHelp = nodeHelp
        self.focus = focus
    }

    var body: some View
    {
        @Bindable var viewModel = self.viewModel

        VStack(spacing: 0)
        {
            RegistryHeaderBar(viewModel: viewModel, focus: self.focus)

            RegistryNodeList(viewModel: viewModel,
                             graphRenderer: self.graphRenderer,
                             editingContext: self.editingContext,
                             nodeHelp: self.nodeHelp,
                             focus: self.focus)
        }
        .searchable(text: $viewModel.searchString, placement: .sidebar)
        .searchFocused(self.focus, equals: .registrySearch)
        .searchPresentationToolbarBehavior(.avoidHidingContent)
        .onChange(of: self.isSearchFocused) { _, focused in
            self.searchFocusChanged(focused)
        }
        // Coming back to the registry without changing its selection still
        // makes its selection the help's subject again.
        .onChange(of: self.isRegistryFocused) { _, focused in
            self.registryFocusChanged(focused)
        }
        // Manual key handling for search-focused mode. When the List has focus these return
        // .ignored, letting the List's native arrow navigation and primaryAction take over.
        .onKeyPress(.upArrow) {
            self.moveSelectionFromSearch(by: -1)
        }
        .onKeyPress(.downArrow) {
            self.moveSelectionFromSearch(by: 1)
        }
        .onKeyPress(.return) {
            self.addSelectedNodesFromSearch()
        }
    }

    private func searchFocusChanged(_ focused: Bool)
    {
        if focused, self.viewModel.selection.isEmpty
        {
            self.viewModel.selectFirstNode()
        }
    }

    private func registryFocusChanged(_ focused: Bool)
    {
        if focused
        {
            self.nodeHelp.showRegistryEntry(self.viewModel.selectedNodes.first)
        }
    }

    private func moveSelectionFromSearch(by offset: Int) -> KeyPress.Result
    {
        guard self.isSearchFocused else { return .ignored }
        self.viewModel.moveSelection(by: offset)
        return .handled
    }

    private func addSelectedNodesFromSearch() -> KeyPress.Result
    {
        guard self.isSearchFocused, !self.viewModel.selection.isEmpty else { return .ignored }
        self.viewModel.addSelectedNodes(graphRenderer: self.graphRenderer, editingContext: self.editingContext)
        // Hand keyboard focus to the canvas so the freshly added node can be
        // arrow-key navigated immediately.
        self.focus.wrappedValue = .canvas
        return .handled
    }
}
