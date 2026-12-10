//
//  RegistryNodeList.swift
//  Fabric Editor
//

import SwiftUI
import Fabric

/// The registry's list: a section per node type, double-click or Return to
/// add, the selection scrolled into view and handed to the Help tab.
struct RegistryNodeList: View
{
    @Bindable var viewModel: NodeRegistryViewModel
    let graphRenderer: GraphRenderer
    let editingContext: GraphCanvasContext
    let nodeHelp: NodeHelpContext
    let focus: FocusState<FabricEditorFocusTarget?>.Binding

    var body: some View
    {
        ScrollViewReader { listProxy in
            List(selection: $viewModel.selection)
            {
                ForEach(viewModel.sections) { section in
                    RegistryNodeSection(section: section)
                }
            }
                        // A little room between the tab rows and the first section. Padding
            // the list's frame, not its content: a macOS List is a table view
            // whose section headers float at the top of its clip view and whose
            // scroll insets AppKit adjusts on its own, so content margins hold
            // for a short list and not for a long one.
            .padding(.top, 6)
            // Diagnostic: isolate source-list group-header layout from the
            // same section diffs, without retaining empty sections.
            .listStyle(.plain)
            .focused(self.focus, equals: .registryList)
            .onAppear()
            {
                viewModel.loadAvailableNodes()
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
            { _ in

                // No context menu ever
                EmptyView()

            } primaryAction: { _ in
                self.addSelectedNodes()
            }
            .overlay
            {
                RegistryNoResults()
                    .opacity(viewModel.hasVisibleNodes ? 0.0 : 1.0)
            }
            .onChange(of: viewModel.selection) { _, newSelection in
                self.selectionChanged(newSelection, listProxy: listProxy)
            }
        }
    }

    private func selectionChanged(_ newSelection: Set<UUID>, listProxy: ScrollViewProxy)
    {
        self.nodeHelp.showRegistryEntry(self.viewModel.selectedNodes.first)
    }

    private func addSelectedNodes()
    {
        self.viewModel.addSelectedNodes(graphRenderer: self.graphRenderer, editingContext: self.editingContext)
        // Hand keyboard focus to the canvas so the freshly added node can be
        // arrow-key navigated immediately.
        self.focus.wrappedValue = .canvas
    }
}
