//
//  StreamInterpolateSettingsView.swift
//  Fabric
//

import Foundation
import SwiftUI

// MARK: - Settings Model

@MainActor
@Observable final class StreamInterpolateSettingsModel
{
    private(set) var positionSource: StreamOperandSource
    private weak var node: StreamInterpolateNode?

    init(node: StreamInterpolateNode)
    {
        self.node = node
        self.positionSource = node.positionSource
    }

    func setPositionSource(_ source: StreamOperandSource)
    {
        node?.setPositionSource(source)
    }

    func refreshFromNode()
    {
        guard let node else { return }
        positionSource = node.positionSource
    }
}

// MARK: - Settings View

struct StreamInterpolateSettingsView: View
{
    let node: StreamInterpolateNode
    @Bindable var model: StreamInterpolateSettingsModel

    var body: some View
    {
        VStack(alignment: .leading)
        {
            StrategyPickerView(model: node.strategySettingsModel)

            Picker("Position Source", selection: Binding(get: { model.positionSource }, set: { model.setPositionSource($0) }))
            {
                ForEach(StreamOperandSource.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .controlSize(.small)
        }
        .padding()
    }
}
