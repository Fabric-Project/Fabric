//
//  PointsComputeSettingsView.swift
//  Fabric
//

import Foundation
import Satin
import SwiftUI

@MainActor
@Observable final class PointsComputeSettingsModel
{
    /// The outputs, inputs and count, applied as they change; the function is the editor's.
    var settings: PointsComputeSettings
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

    private weak var node: PointsComputeNode?

    init(node: PointsComputeNode)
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

struct PointsComputeSettingsView: View
{
    @Bindable var model: PointsComputeSettingsModel

    var body: some View
    {
        VStack(alignment: .leading, spacing: 12)
        {
            CodeEditorGuidance(
                "Write points on the GPU with a Metal function. `pointsCompute(id, uniforms, inputs, point)` fills point `id` of `uniforms.count`: its position and the attributes turned on below. `uniforms.time`, `uniforms.deltaTime` and `uniforms.parameters` come from the node; read a stream input with `inputs.name.read(id)`, and its length with `inputs.name.count()`.",
                guide: "[Metal Shading Language specification ↗](https://developer.apple.com/metal/Metal-Shading-Language-Specification.pdf)")

            HStack
            {
                Toggle("Normals", isOn: $model.settings.hasNormals)
                Toggle("Colors", isOn: $model.settings.hasColors)
                Toggle("Sizes", isOn: $model.settings.hasSizes)
                Toggle("Texture Coordinates", isOn: $model.settings.hasTexcoords)
            }

            HStack(alignment: .top)
            {
                PointsCustomAttributesEditor(attributes: $model.settings.customAttributes, requiringIdentifiers: true)
                StreamKernelFieldsEditor(title: "Stream Inputs", fields: $model.settings.streamInputs)
            }

            StreamKernelCountSourcePicker(countSource: $model.settings.countSource, inputs: model.settings.normalized().streamInputs)

            MetalKernelDeclarations(declarations: PointsComputeNode.declarations(for: model.settings.normalized()))

            MetalKernelCodeEditor(model: model.editor)
        }
        .padding(10)
    }
}
