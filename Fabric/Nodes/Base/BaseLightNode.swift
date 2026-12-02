//
//  BaseLightNode.swift
//  Fabric
//

import Foundation
import Satin
import SwiftUI

/// What every light node shares: its shadow map's resolution, a setting rather than an input, as a
/// new resolution makes a new map.
open class BaseLightNode<LightType: Satin.Light>: ObjectNode<LightType>
{
    public private(set) var shadowSettings: LightShadowSettings = .standard
    {
        didSet
        {
            guard shadowSettings != oldValue else { return }
            applyShadowResolution()
            performOnMainAsync { [weak self] in self?._shadowSettingsModelStorage?.refreshFromNode() }
        }
    }

    override public var settings: (any NodeSettings)? { shadowSettings }

    override public func apply(_ settings: any NodeSettings)
    {
        guard let settings = settings as? LightShadowSettings else { return }
        shadowSettings = settings.normalized()
        super.apply(settings)
    }

    public required init(context: Context)
    {
        super.init(context: context)
    }

    /// A light node whose shadow map has the resolution `settings` choose from the start.
    public convenience init(context: Context, settings: LightShadowSettings)
    {
        self.init(context: context)
        setSettings(settings)
    }

    public required init(from decoder: any Decoder) throws
    {
        try super.init(from: decoder)
        // Observers don't run in an initializer: the light takes it when it starts.
        shadowSettings = ((try? LightShadowSettings(from: decoder)) ?? .standard).normalized()
    }

    /// Gives the light's shadow the resolution the settings choose. Light nodes call it as they
    /// set their light up.
    public func applyShadowResolution()
    {
        guard let shadow = object?.shadow else { return }
        let side = shadowSettings.shadowResolution
        shadow.resolution = (side, side)
    }

    // MARK: - Settings View

    override public func providesSettingsView() -> Bool { true }

    override public var settingsSize: SettingsViewSize { .Mini }

    override public func settingsView() -> AnyView
    {
        performOnMainSync { AnyView(LightShadowSettingsView(model: shadowSettingsModel)) }
    }

    /// Nil until a settings view asks for it.
    private var _shadowSettingsModelStorage: LightShadowSettingsModel?

    var shadowSettingsModel: LightShadowSettingsModel
    {
        performOnMainSync
        {
            if let model = _shadowSettingsModelStorage { return model }
            let model = LightShadowSettingsModel(node: self, settings: shadowSettings)
            _shadowSettingsModelStorage = model
            return model
        }
    }
}
