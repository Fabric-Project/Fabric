//
//  RegistryToggleButton.swift
//  Fabric Editor
//

import SwiftUI
import Fabric

/// One toggle of the registry's second row: an icon for a node type, the
/// plugin's name as a text tab for a plugin.
struct RegistryToggleButton: View
{
    let toggle: RegistryToggle
    let isSelected: Bool
    let action: () -> Void

    var body: some View
    {
        switch toggle
        {
        case .nodeType:
            IconTabButton(toggle.title,
                          systemImage: toggle.systemImage,
                          isSelected: isSelected,
                          action: action)

        case .plugin:
            TextTabButton(toggle.title,
                          isSelected: isSelected,
                          action: action)
        }
    }
}
