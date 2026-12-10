//
//  HelpSourceCaption.swift
//  Fabric
//

import SwiftUI

/// The Help tab's closing caption: the node's plugin with its version and
/// author, the file a file-backed node is made from, and the plugin's
/// identifier, selectable for bug reports.
struct HelpSourceCaption: View
{
    let source: NodeHelpContext.Source

    var body: some View
    {
        VStack(alignment: .leading)
        {
            if let pluginVersion = source.pluginVersion
            {
                Text("\(source.pluginName) \(pluginVersion)")
            }
            else
            {
                Text(source.pluginName)
            }

            if let pluginAuthor = source.pluginAuthor
            {
                Text("By \(pluginAuthor)")
            }

            if let fileName = source.fileName
            {
                Text(fileName)
            }

            Text(source.pluginID)
                .textSelection(.enabled)
        }
        .font(.caption2)
        .foregroundStyle(.tertiary)
    }
}
