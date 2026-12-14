//
//  ExecutionPolicySettings.swift
//  Fabric
//

import SwiftUI

/// The settings of a node whose only setting is its Execution Policy. It is a setting where graph
/// data has no business changing it, such as when a file loads.
public struct ExecutionPolicySettings: NodeSettings
{
    public var executionPolicy: Node.ExecutionPolicy

    public static let defaults = ExecutionPolicySettings(executionPolicy: .synchronous)

    public init(executionPolicy: Node.ExecutionPolicy)
    {
        self.executionPolicy = executionPolicy
    }
}

/// The Execution Policy picker, with what each choice means for the node.
struct ExecutionPolicySettingsView: View
{
    @Bindable var model: NodeSettingsModel<ExecutionPolicySettings>
    let caption: String

    var body: some View
    {
        Form
        {
            Picker("Execution Policy", selection: $model.settings.executionPolicy)
            {
                ForEach(Node.ExecutionPolicy.allCases, id: \.self) { Text($0.label).tag($0) }
            }
            Text(caption)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding()
    }
}
