//
//  StreamDistanceMatrixSettingsView.swift
//  Fabric
//

import Foundation
import SwiftUI

@MainActor
@Observable final class StreamDistanceMatrixSettingsModel
{
    var maximumPairs: Int
    {
        didSet
        {
            guard maximumPairs != node?.maximumPairs else { return }
            node?.setMaximumPairs(maximumPairs)
        }
    }
    private weak var node: StreamDistanceMatrixNode?

    /// The most elements measured in full at this many pairs.
    var elementCount: Int { StreamDistanceMatrixNode.elementCount(withinPairs: maximumPairs) }
    /// The GPU memory the three outputs take at this many pairs.
    var memoryByteCount: Int64 { Int64(maximumPairs) * Int64(StreamDistanceMatrixNode.bytesPerPair) }

    init(node: StreamDistanceMatrixNode)
    {
        self.node = node
        self.maximumPairs = node.maximumPairs
    }

    func refreshFromNode()
    {
        guard let node, maximumPairs != node.maximumPairs else { return }
        maximumPairs = node.maximumPairs
    }
}

// MARK: - Settings View

struct StreamDistanceMatrixSettingsView: View
{
    let node: StreamDistanceMatrixNode
    @Bindable var model: StreamDistanceMatrixSettingsModel

    var body: some View
    {
        VStack(alignment: .leading)
        {
            StrategyPickerView(model: node.strategySettingsModel)

            LabeledContent("Maximum Pairs")
            {
                TextField("Maximum Pairs", value: $model.maximumPairs, format: .number)
                    .labelsHidden()
                    .controlSize(.small)
            }

            Text("Up to \(model.elementCount.formatted()) elements, \(model.memoryByteCount.formatted(.byteCount(style: .memory))) of GPU memory")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding()
    }
}
