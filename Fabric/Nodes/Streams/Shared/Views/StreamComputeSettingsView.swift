//
//  StreamComputeSettingsView.swift
//  Fabric
//

import Foundation
import Satin
import SwiftUI

@MainActor
@Observable final class StreamComputeSettingsModel
{
    /// The inputs, outputs and count, applied as they change; the function is the editor's.
    var settings: StreamComputeSettings
    {
        didSet
        {
            guard let node, settings != node.computeSettings else { return }
            var applied = settings
            applied.kernelSource = node.computeSettings.kernelSource
            node.setSettings(applied)
        }
    }
    let editor: MetalKernelEditorModel

    private weak var node: StreamComputeNode?

    init(node: StreamComputeNode)
    {
        self.node = node
        self.settings = node.computeSettings
        self.editor = MetalKernelEditorModel(node: node)
    }

    func refreshFromNode()
    {
        guard let node else { return }
        if settings != node.computeSettings { settings = node.computeSettings }
        editor.refreshFromNode()
    }
}

// MARK: - Settings View

struct StreamComputeSettingsView: View
{
    @Bindable var model: StreamComputeSettingsModel

    var body: some View
    {
        VStack(alignment: .leading, spacing: 12)
        {
            CodeEditorGuidance(
                "Write streams on the GPU with a Metal function. `streamCompute(id, uniforms, inputs, out)` fills element `id` of every output below: `uniforms.count` of them, or the counted input's `inputs.name.count()`. `uniforms.time`, `uniforms.deltaTime` and `uniforms.parameters` come from the node; read an input with `inputs.name.read(id)`.",
                guide: "[Metal Shading Language specification ↗](https://developer.apple.com/metal/Metal-Shading-Language-Specification.pdf)")

            HStack(alignment: .top)
            {
                StreamKernelFieldsEditor(title: "Inputs", fields: $model.settings.inputs)
                StreamKernelFieldsEditor(title: "Outputs", fields: $model.settings.outputs)
            }

            StreamKernelCountSourcePicker(countSource: $model.settings.countSource, inputs: model.settings.normalized().inputs)

            MetalKernelDeclarations(declarations: StreamComputeNode.declarations(for: model.settings.normalized()))

            MetalKernelCodeEditor(model: model.editor)
        }
        .padding(10)
    }
}
