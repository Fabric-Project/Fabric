//
//  StreamSplitSettingsView.swift
//  Fabric
//

import Foundation
import SwiftUI

@MainActor
@Observable final class StreamSplitSettingsModel
{
    var mode: StreamSplitMode
    {
        didSet
        {
            guard mode != node?.mode else { return }
            node?.setMode(mode)
        }
    }
    var streamCount: Int
    {
        didSet
        {
            guard streamCount != node?.streamCount else { return }
            node?.setStreamCount(streamCount)
        }
    }
    private weak var node: StreamSplitNode?

    init(node: StreamSplitNode)
    {
        self.node = node
        self.mode = node.mode
        self.streamCount = node.streamCount
    }

    func refreshFromNode()
    {
        guard let node else { return }
        if mode != node.mode { mode = node.mode }
        if streamCount != node.streamCount { streamCount = node.streamCount }
    }
}

// MARK: - Settings View

struct StreamSplitSettingsView: View
{
    let node: StreamSplitNode
    @Bindable var model: StreamSplitSettingsModel

    var body: some View
    {
        VStack(alignment: .leading)
        {
            StrategyPickerView(model: node.strategySettingsModel)

            Picker("Mode", selection: $model.mode)
            {
                ForEach(StreamSplitMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .controlSize(.small)

            Stepper(value: $model.streamCount, in: streamSplitMinimumStreamCount...streamSplitMaximumStreamCount)
            {
                Text("Streams \(model.streamCount)")
            }
        }
        .padding()
    }
}
