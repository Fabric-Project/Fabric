//
//  SampleLibrary.swift
//  Fabric Editor
//

import Foundation

/// The sample documents embedded in the app: Xcode copies Fabric-Samples' Samples
/// and Assets folders into its resources, side by side.
enum SampleLibrary
{
    /// A sample document, or a folder of them.
    struct Item: Identifiable
    {
        let url: URL
        let title: String
        /// Nil for a document.
        let children: [Item]?

        var id: URL { self.url }
    }

    static let samplesDirectory = Bundle.main.resourceURL?.appending(path: "Samples", directoryHint: .isDirectory).standardizedFileURL

    /// Everything the Help menu lists. Read once: the app's contents don't change while it runs.
    static let items: [Item] = samplesDirectory.map { topLevelItems(in: $0) } ?? []

    /// Whether `url` is one of the app's own samples.
    static func contains(_ url: URL) -> Bool
    {
        guard let samplesDirectory else { return false }
        return url.standardizedFileURL.pathComponents.starts(with: samplesDirectory.pathComponents)
    }

    /// The order to learn in. Any other folder follows, by name.
    private static let leadingFolders = ["Getting Started", "Topics", "Showcase"]

    static func topLevelItems(in directory: URL) -> [Item]
    {
        let items = self.items(in: directory)
        let leading = leadingFolders.compactMap { folder in items.first { $0.title == folder } }
        return leading + items.filter { leadingFolders.contains($0.title) == false }
    }

    /// The folders and documents directly inside `directory`, in Finder's order. Folders with no documents are left out.
    private static func items(in directory: URL) -> [Item]
    {
        let contents = (try? FileManager.default.contentsOfDirectory(at: directory,
                                                                     includingPropertiesForKeys: [.isDirectoryKey],
                                                                     options: .skipsHiddenFiles)) ?? []
        return contents
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            .compactMap { url in
                if (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
                {
                    let children = self.items(in: url)
                    return children.isEmpty ? nil : Item(url: url, title: url.lastPathComponent, children: children)
                }
                guard url.pathExtension == "fabric" else { return nil }
                return Item(url: url, title: url.deletingPathExtension().lastPathComponent, children: nil)
            }
    }
}
