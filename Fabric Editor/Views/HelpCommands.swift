//
//  HelpCommands.swift
//  Fabric Editor
//

import SwiftUI
import AppKit

/// The Help menu: where to learn, talk and report bugs, then the embedded
/// samples, one submenu per folder.
struct HelpCommands: Commands
{
    var body: some Commands
    {
        CommandGroup(replacing: .help)
        {
            Link("Learn", destination: URL(string: "https://fabric.graphics")!)
            Link("Join Discord", destination: URL(string: "https://discord.com/invite/CrG92BG7xp")!)
            Link("File a Bug", destination: URL(string: "https://github.com/Fabric-Project/Fabric/issues/new")!)

            Divider()

            SampleMenuItems(items: SampleLibrary.items)
        }
    }
}

private struct SampleMenuItems: View
{
    let items: [SampleLibrary.Item]

    var body: some View
    {
        ForEach(self.items)
        { item in
            if let children = item.children
            {
                Menu(item.title)
                {
                    SampleMenuItems(items: children)
                }
            }
            else
            {
                Button(item.title)
                {
                    self.open(item)
                }
            }
        }
    }

    private func open(_ item: SampleLibrary.Item)
    {
        // Read-only, so editing a sample asks to duplicate it instead of changing the app.
        // This fails only where the app's files already can't be written.
        try? FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: item.url.path(percentEncoded: false))

        NSDocumentController.shared.openDocument(withContentsOf: item.url, display: true)
        { _, _, error in
            if let error
            {
                NSDocumentController.shared.presentError(error)
            }
        }
    }
}
