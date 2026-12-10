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
    let declaredPortsCache: DeclaredPortsCache

    var body: some View
    {
        if let topic = nodeHelp.topic
        {
            let portLists = self.portLists(for: topic.ports)

            InspectorStack
            {
                VStack(alignment: .leading)
                {
                    InspectorSectionHeading(topic.title)
                    
                    if let subtitle = topic.subtitle
                    {
                        Text(subtitle)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                
                Text(topic.nodeDescription)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)

                if !portLists.inputs.isEmpty
                {
                    HelpPortList(title: "Inputs", ports: portLists.inputs)
                }

                if !portLists.outputs.isEmpty
                {
                    HelpPortList(title: "Outputs", ports: portLists.outputs)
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

    /// A canvas node's own ports, or the ports a registry entry's class
    /// declares, read through the cache.
    private func portLists(for ports: NodeHelpContext.Ports) -> DeclaredPortsCache.PortLists
    {
        switch ports
        {
        case let .instance(inputs, outputs):
            return DeclaredPortsCache.PortLists(inputs: inputs, outputs: outputs)

        case let .declared(nodeClass):
            return self.declaredPortsCache.portLists(declaredBy: nodeClass)
        }
    }
}
