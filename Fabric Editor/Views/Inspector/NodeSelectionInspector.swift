//
//  NodeSelectionInspector.swift
//  Fabric
//
//  Created by Anton Marini on 4/29/25.
//

import SwiftUI
import Fabric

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

    /// Held here, not by the Help tab, so it outlives switching tabs.
    @State private var declaredPortsCache = DeclaredPortsCache()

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
                InspectorParametersTab(currentGraph: currentGraph)

            case .help:
                InspectorHelpTab(nodeHelp: self.nodeHelp,
                                 declaredPortsCache: self.declaredPortsCache)
                    .frame(maxHeight: .infinity)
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
