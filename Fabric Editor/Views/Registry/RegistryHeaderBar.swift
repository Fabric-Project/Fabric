//
//  RegistryHeaderBar.swift
//  Fabric Editor
//

import SwiftUI
import Fabric

/// The registry's two tab rows: the categories, and the current category's
/// toggles. Choosing a category, or a toggle, hands focus to the search field
/// so the arrow keys keep moving through the list.
struct RegistryHeaderBar: View
{
    let viewModel: NodeRegistryViewModel
    let focus: FocusState<FabricEditorFocusTarget?>.Binding

    var body: some View
    {
        VStack(spacing: 0)
        {
            IconTabBar
            {
                ForEach(RegistryCategory.allCases, id: \.self) { category in

                    IconTabButton(category.title,
                                  systemImage: category.systemImage,
                                  isSelected: category == viewModel.category) {
                        viewModel.selectCategory(category)
                        self.focus.wrappedValue = .registrySearch
                    }
                }
            }

            SecondaryIconTabBar
            {
                ForEach(viewModel.availableToggles, id: \.self) { toggle in

                    IconTabButton(toggle.title,
                                  systemImage: toggle.systemImage,
                                  isSelected: viewModel.isToggleEnabled(toggle)) {
                        viewModel.toggle(toggle)
                        self.focus.wrappedValue = .registrySearch
                    }
                }
            }
        }
    }
}
