//
//  NodeSettingsModel.swift
//  Fabric
//

import Foundation

/// A settings view's model for a node whose settings view edits its `NodeSettings` value as a
/// whole. An edit applies through `setSettings(_:)`; the node calls `refreshFromNode()` through
/// `performOnMainAsync` when its settings change elsewhere, such as from undo or the procedural API.
@MainActor
@Observable final class NodeSettingsModel<Settings: NodeSettings>
{
    var settings: Settings
    {
        didSet
        {
            guard let node, settings != node.settings as? Settings else { return }
            node.setSettings(settings)
        }
    }

    private weak var node: Node?

    init(node: Node, settings: Settings)
    {
        self.node = node
        self.settings = settings
    }

    func refreshFromNode()
    {
        guard let current = node?.settings as? Settings, current != settings else { return }
        settings = current
    }
}
