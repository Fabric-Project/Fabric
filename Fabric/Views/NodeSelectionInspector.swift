//
//  NodeSelectionInspector.swift
//  Fabric
//
//  Created by Anton Marini on 4/29/25.
//

import SwiftUI
import Satin
import UniformTypeIdentifiers

public struct NodeSelectionInspector: View
{
    private enum InspectorTab
    {
        case parameters
        case help
    }

    let editingContext: GraphCanvasContext
    let nodeHelp: NodeHelpContext

    /// The editor-wide focus state, read so the canvas taking focus makes its
    /// selection the help's subject again.
    private let focus: FocusState<FabricEditorFocusTarget?>.Binding

    @State private var selectedTab: InspectorTab = .parameters

    public init(editingContext: GraphCanvasContext, nodeHelp: NodeHelpContext, focus: FocusState<FabricEditorFocusTarget?>.Binding)
    {
        self.editingContext = editingContext
        self.nodeHelp = nodeHelp
        self.focus = focus
    }

    public var body: some View {

        let currentGraph = self.editingContext.currentGraph
        let selectedNodes = currentGraph.selectedNodes
        let isCanvasFocused = self.focus.wrappedValue == .canvas

        VStack(spacing: 0)
        {
            IconTabBar
            {
                IconTabButton(selectedNodes.isEmpty ? "Document" : "Node",
                              systemImage: selectedNodes.isEmpty ? "doc" : "app.connected.to.app.below.fill",
                              isSelected: self.selectedTab == .parameters) {
                    self.selectedTab = .parameters
                }

                IconTabButton("Help",
                              systemImage: "questionmark.circle",
                              isSelected: self.selectedTab == .help) {
                    self.selectedTab = .help
                }
            }

            switch self.selectedTab
            {
            case .parameters:
                InspectorParametersTab(currentGraph: currentGraph, selectedNodes: selectedNodes)

            case .help:
                InspectorHelpTab(nodeHelp: self.nodeHelp)
            }
            
            Spacer()
        }
        .onChange(of: selectedNodes.map(\.id)) {
            self.showCanvasSelectionHelp(in: currentGraph)
        }
        .onChange(of: isCanvasFocused) { _, focused in
            if focused
            {
                self.showCanvasSelectionHelp(in: currentGraph)
            }
        }
    }

    /// Hands the canvas selection to the Help tab: the node last clicked when
    /// it is still selected, otherwise the last of the selection.
    private func showCanvasSelectionHelp(in graph: Graph)
    {
        let selectedNodes = graph.selectedNodes
        let selectedNode = selectedNodes.first { $0.id == graph.lastNode?.id } ?? selectedNodes.last
        self.nodeHelp.showCanvasNode(selectedNode)
    }
}

/// The inspector's first tab: the document's published parameters and a card
/// per selected node.
private struct InspectorParametersTab: View
{
    let currentGraph: Graph
    let selectedNodes: [Node]

    var body: some View
    {
        InspectorStack
        {
            InspectorSection("Published")
            {
                ParameterGroupView(parameterGroup:currentGraph.publishedParameterGroup)
                    // publishedParameterGroup is a plain class rebuilt in
                    // place, invisible to observation — but every rebuild
                    // bumps connectionRevision, so re-identify just this
                    // view (not the whole inspector) to pick up the new params.
                    .id(currentGraph.connectionRevision)
            }

            InspectorSectionHeading("Selected")

            ForEach(selectedNodes) { node in
                SelectedNodeCard(nodeViewModel: currentGraph.viewModel(for: node),
                                 fileContentTypes: Self.fileContentTypes(for: node))
            }
        }
    }

    private static func fileContentTypes(for node: Node) -> [UTType]
    {
        if let dropTarget = type(of: node) as? any NodeFileLoadingProtocol.Type {
            return dropTarget.supportedContentTypes
        }
        return [.data]
    }
}

/// The inspector's Help tab: the description of the node last chosen in the
/// registry or on the canvas. It scrolls, so a long description never resizes
/// anything around it.
private struct InspectorHelpTab: View
{
    let nodeHelp: NodeHelpContext

    var body: some View
    {
        if let topic = nodeHelp.topic
        {
            InspectorStack
            {
                VStack(alignment: .leading)
                {
                    InspectorSectionHeading(topic.title)

                    if let subtitle = topic.subtitle
                    {
                        Text(subtitle)
                            .foregroundStyle(.secondary)
                    }
                }

                Text(topic.nodeDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        else
        {
            ContentUnavailableView("No Selection",
                                   systemImage: "questionmark.circle",
                                   description: Text("Select a node in the sidebar or on the canvas."))
        }
    }
}

/// One inspector card per selected node. A separate view so each card
/// observes only its own NodeViewModel — renaming one node or toggling its
/// settings re-evaluates that card alone, not every card in the inspector.
private struct SelectedNodeCard: View
{
    @Bindable var nodeViewModel: NodeViewModel
    let fileContentTypes: [UTType]

    var body: some View
    {
        // Read the port list unconditionally: it is the card's only observable
        // signal that the node's parameters changed (parameterGroup is a plain
        // class rebuilt in place), and it must fire even while the params
        // branch below is absent. identitySignature (not plain id) so a
        // Settings-driven type change (e.g. Switch/Gate's Type picker) also
        // re-identifies the view — see Port.identitySignature.
        let portSignature = nodeViewModel.ports.map(\.identitySignature)

        GroupBox
        {
            VStack(alignment: .leading) {

                label
                    .padding(.horizontal, 5)

                if nodeViewModel.providesSettingsView() {
                    Toggle("Settings", isOn: $nodeViewModel.showSettings)
                        .toggleStyle(.switch)
                        .controlSize(.mini)
                        .padding(.horizontal, 5)
                }

                if nodeViewModel.parameterGroup.params.contains(where: ParameterGroupView.hasEditor) {

                    Divider()

                    ParameterGroupView(parameterGroup: nodeViewModel.parameterGroup,
                                       fileContentTypes: fileContentTypes)
                        .id(portSignature)
                }
            }
        }
    }

    @ViewBuilder private var label: some View
    {
        if let subtitle = nodeViewModel.subtitle
        {
            VStack(alignment: .leading) {
                Text(subtitle).foregroundStyle(.primary).bold()
                Text(nodeViewModel.title).foregroundStyle(.secondary).bold()
            }
        }
        else
        {
            Text(nodeViewModel.title).foregroundStyle(.primary).bold()
        }
    }
}
