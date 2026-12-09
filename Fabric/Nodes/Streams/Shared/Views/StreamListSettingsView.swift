//
//  StreamListSettingsView.swift
//  Fabric
//

import Foundation
import Metal
import Satin
import SwiftUI

/// The streams in a stream-list node's settings view, applied as they change.
@MainActor
@Observable final class StreamListSettingsModel
{
    var streams: [StreamKernelField]
    {
        didSet
        {
            guard streams != current() else { return }
            apply(StreamListSettings(streams: streams))
        }
    }

    // Constants, so Observation doesn't track them.
    private let current: () -> [StreamKernelField]
    private let apply: (StreamListSettings) -> Void

    init(current: @escaping () -> [StreamKernelField], apply: @escaping (StreamListSettings) -> Void)
    {
        self.current = current
        self.apply = apply
        self.streams = current()
    }

    func refreshFromNode()
    {
        let streams = current()
        if self.streams != streams { self.streams = streams }
    }
}

struct StreamListSettingsView: View
{
    @Bindable var model: StreamListSettingsModel
    let guidance: String

    var body: some View
    {
        VStack(alignment: .leading, spacing: 12)
        {
            Text(guidance)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            StreamKernelFieldsEditor(title: "Streams", fields: $model.streams)
            Text("Up to \(StreamListSettings.maximumStreams) streams. The first is the one counted.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(10)
    }
}
