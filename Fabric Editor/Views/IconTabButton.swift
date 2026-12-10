//
//  IconTabButton.swift
//  Fabric
//

import SwiftUI

/// One icon tab of an `IconTabBar`: the accent colour when selected, a dimmed
/// secondary otherwise, with its title as the tooltip.
public struct IconTabButton: View
{
    private let title: String
    private let systemImage: String
    private let isSelected: Bool
    private let action: () -> Void

    public init(_ title: String, systemImage: String, isSelected: Bool, action: @escaping () -> Void)
    {
        self.title = title
        self.systemImage = systemImage
        self.isSelected = isSelected
        self.action = action
    }

    public var body: some View
    {
        Button(title, systemImage: systemImage, action: action)
            .labelStyle(.iconOnly)
            .buttonStyle(.plain)
            .foregroundStyle(isSelected ? Color.accentColor : Color.secondary.opacity(0.5))
            .help(title)
    }
}
