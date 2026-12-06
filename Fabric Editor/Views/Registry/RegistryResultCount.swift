//
//  RegistryResultCount.swift
//  Fabric Editor
//

import SwiftUI

/// The registry's node count: "512 Nodes" when the list shows every node,
/// "24 of 512 Nodes" when the category, toggle or search narrows it.
struct RegistryResultCount: View
{
    let viewModel: NodeRegistryViewModel

    var body: some View
    {
        Group
        {
            if viewModel.isFiltered
            {
                Text("\(viewModel.visibleNodes.count) of \(viewModel.totalNodeCount) Nodes")
            }
            else
            {
                Text("\(viewModel.totalNodeCount) Nodes")
            }
        }
        .font(.caption2)
        .foregroundStyle(.tertiary)
        .monospacedDigit()
    }
}
