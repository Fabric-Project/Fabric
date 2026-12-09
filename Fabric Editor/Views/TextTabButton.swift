//
//  TextTabButton.swift
//  Fabric Editor
//

import SwiftUI

/// A small text tab, as Xcode's Local / Cloud switch: a pill of the system
/// tint behind the title when selected, plain secondary text otherwise.
/// For tabs a name reads better as than an icon, such as plugins.
struct TextTabButton: View
{
    private let title: String
    private let isSelected: Bool
    private let action: () -> Void

    init(_ title: String, isSelected: Bool, action: @escaping () -> Void)
    {
        self.title = title
        self.isSelected = isSelected
        self.action = action
    }

    var body: some View
    {
        Button(action: action)
        {
            Text(title)
                .font(.caption)
                .lineLimit(1)
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .foregroundStyle(isSelected ? Color.white : Color.secondary)
                .background(isSelected ? Color.accentColor : Color.clear,
                            in: .rect(cornerRadius: 5, style: .continuous))
                .contentShape(.rect(cornerRadius: 5, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(title)
    }
}
