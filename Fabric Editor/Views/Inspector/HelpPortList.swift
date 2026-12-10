//
//  HelpPortList.swift
//  Fabric
//

import SwiftUI

/// One of the Help tab's port sections, Inputs or Outputs: each port's name
/// and type, with its description beneath when it has one.
struct HelpPortList: View
{
    let title: String
    let ports: [NodeHelpContext.PortSummary]

    var body: some View
    {
        InspectorSection(title)
        {
            VStack(alignment: .leading, spacing:8)
            {
                ForEach(ports) { port in
                    HelpPortRow(port: port)
                    
                    if (port.id != ports.last?.id)
                    {
                        Divider()
                    }
                }
            }
        }
    }
}

/// A port's name and type on one line, and its description beneath.
struct HelpPortRow: View
{
    let port: NodeHelpContext.PortSummary

    var body: some View
    {
        VStack(alignment: .leading, spacing:8)
        {
            HStack(alignment: .firstTextBaseline)
            {
                Text(port.name)
                    .font(.caption)
                    .fontWeight(.bold)

                Spacer()

                Text(port.typeName)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }

            if !port.portDescription.isEmpty
            {
                Text(port.portDescription)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
