//
//  LightShadowSettings.swift
//  Fabric
//

import Foundation
import SwiftUI

/// The settings every light node shares: how many texels its shadow map has a side. A new
/// resolution makes a new shadow map, so it is set once, not driven every frame.
public struct LightShadowSettings: NodeSettings
{
    public var shadowResolution: Int

    public init(shadowResolution: Int)
    {
        self.shadowResolution = shadowResolution
    }

    /// The resolutions the settings offer; a point light draws six maps of one.
    public static let shadowResolutions = [512, 1024, 2048, 4096]

    public static let standard = LightShadowSettings(shadowResolution: 1024)

    /// One of the offered resolutions: the nearest, for a value from elsewhere.
    func normalized() -> LightShadowSettings
    {
        let nearest = Self.shadowResolutions.min { abs($0 - shadowResolution) < abs($1 - shadowResolution) } ?? Self.standard.shadowResolution
        return LightShadowSettings(shadowResolution: nearest)
    }

    private enum CodingKeys: String, CodingKey
    {
        case shadowResolution = "lightShadowResolution"
    }
}

/// A light node's settings as its settings view edits them.
@MainActor
@Observable final class LightShadowSettingsModel
{
    var shadowResolution: Int
    {
        didSet
        {
            guard let node, shadowResolution != (node.settings as? LightShadowSettings)?.shadowResolution else { return }
            node.setSettings(LightShadowSettings(shadowResolution: shadowResolution))
        }
    }

    private weak var node: Node?

    init(node: Node, settings: LightShadowSettings)
    {
        self.node = node
        self.shadowResolution = settings.shadowResolution
    }

    func refreshFromNode()
    {
        guard let node, let current = node.settings as? LightShadowSettings, current.shadowResolution != shadowResolution else { return }
        shadowResolution = current.shadowResolution
    }
}

/// The light settings: the shadow map's resolution.
struct LightShadowSettingsView: View
{
    @Bindable var model: LightShadowSettingsModel

    var body: some View
    {
        Picker("Shadow Resolution", selection: $model.shadowResolution)
        {
            ForEach(LightShadowSettings.shadowResolutions, id: \.self) { resolution in
                Text("\(resolution) × \(resolution)").tag(resolution)
            }
        }
        .help("Texels a side in the shadow map. More is sharper and costs memory and time: a point light draws six maps.")
    }
}
