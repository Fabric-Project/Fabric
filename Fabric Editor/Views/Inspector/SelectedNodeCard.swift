//
//  SelectedNodeCard.swift
//  Fabric
//

import SwiftUI
import Fabric
import UniformTypeIdentifiers

/// One inspector card per selected node. A separate view so each card
/// observes only its own NodeViewModel — renaming one node or toggling its
/// settings re-evaluates that card alone, not every card in the inspector.
struct SelectedNodeCard: View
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
