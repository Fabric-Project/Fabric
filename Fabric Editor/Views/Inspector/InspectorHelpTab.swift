//
//  InspectorHelpTab.swift
//  Fabric
//

import SwiftUI

/// The inspector's Help tab: the description of the node last chosen in the
/// registry or on the canvas. It scrolls, so a long description never resizes
/// anything around it.
struct InspectorHelpTab: View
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

                if !topic.inputs.isEmpty
                {
                    HelpPortList(title: "Inputs", ports: topic.inputs)
                }

                if !topic.outputs.isEmpty
                {
                    HelpPortList(title: "Outputs", ports: topic.outputs)
                }

                Spacer()
                
                Divider()
                
                HelpNodeTraits(topic: topic)
                
                HelpSourceCaption(source: topic.source)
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
