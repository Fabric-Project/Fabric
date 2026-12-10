//
//  HelpNodeTraits.swift
//  Fabric
//

import SwiftUI
import Fabric

/// The Help tab's node facts, above its source caption: the node type, and
/// how the renderer schedules the node, by execution mode and time mode.
struct HelpNodeTraits: View
{
    let topic: NodeHelpContext.Topic

    var body: some View
    {
        Grid(alignment: .leading)
        {
            GridRow
            {
                Text("Type")
                Text(topic.nodeType.description)
            }

            GridRow
            {
                Text("Execution Mode")
                Text(topic.executionMode.rawValue)
            }

            GridRow
            {
                Text("Time Mode")
                Text(topic.timeMode.rawValue)
            }
        }
        .font(.caption2)
        .foregroundStyle(.tertiary)
    }
}
