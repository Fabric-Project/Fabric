//
//  RegistryNodeRow.swift
//  Fabric Editor
//

import SwiftUI
import Fabric

/// One line per row, so a row never changes height: the node's description is
/// the inspector's Help tab. A node from a plugin bundle carries a puzzle
/// piece, with the plugin's name on hover.
struct RegistryNodeRow: View
{
    let node: NodeClassWrapper

    var body: some View
    {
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
    }
}
