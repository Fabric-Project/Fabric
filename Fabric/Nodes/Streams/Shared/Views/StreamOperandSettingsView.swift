//
//  StreamOperandSettingsView.swift
//  Fabric
//

import Foundation
import SwiftUI

@MainActor
@Observable final class StreamOperandSettingsModel
{
    private(set) var operands: [StreamOperand] = []
    /// Each current operand's source, defaults resolved.
    private(set) var sources: [String: StreamOperandSource] = [:]
    private weak var node: StreamOperandNode?

    init(node: StreamOperandNode)
    {
        self.node = node
        self.operands = node.currentOperands
        self.sources = Self.resolvedSources(of: node)
    }

    private static func resolvedSources(of node: StreamOperandNode) -> [String: StreamOperandSource]
    {
        Dictionary(uniqueKeysWithValues: node.currentOperands.map { ($0.key, node.source(of: $0.key)) })
    }

    func source(of key: String) -> StreamOperandSource { sources[key] ?? .value }

    func setSource(_ source: StreamOperandSource, for key: String)
    {
        node?.setSource(source, for: key)
    }

    func refreshFromNode()
    {
        guard let node else { return }
        operands = node.currentOperands
        sources = Self.resolvedSources(of: node)
    }
}

// MARK: - Settings View

struct StreamOperandSettingsView: View
{
    let node: StreamOperandNode
    @Bindable var model: StreamOperandSettingsModel

    var body: some View
    {
        VStack(alignment: .leading)
        {
            if type(of: node).strategyOptions.count > 1
            {
                StrategyPickerView(model: node.strategySettingsModel)
            }

            ForEach(model.operands, id: \.key) { operand in
                Picker("\(operand.name) Source", selection: Binding(get: { model.source(of: operand.key) },
                                                                     set: { model.setSource($0, for: operand.key) }))
                {
                    ForEach(StreamOperandSource.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .controlSize(.small)
            }
        }
        .padding()
    }
}
