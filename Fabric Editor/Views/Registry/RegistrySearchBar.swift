//
//  RegistrySearchBar.swift
//  Fabric Editor
//

import SwiftUI
import Fabric

/// The registry's search field, pinned below the list, with the node count
/// centred beneath it: every node when nothing narrows the list, otherwise how
/// many of them the category, toggle and search leave.
///
/// A small rounded field, with a clear button while it has text.
/// It sits outside the list's scroll view, so it never scrolls away.
struct RegistrySearchBar: View
{
    @Bindable var viewModel: NodeRegistryViewModel
    let focus: FocusState<FabricEditorFocusTarget?>.Binding

    var body: some View
    {
        VStack(spacing: 0)
        {
            Divider()

            VStack
            {
                HStack(spacing: 4)
                {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)

                    TextField("Search", text: $viewModel.searchString)
                        .textFieldStyle(.plain)
                        .focused(self.focus, equals: .registrySearch)
                        .autocorrectionDisabled()
                        .submitLabel(.search)

                    if !viewModel.searchString.isEmpty
                    {
                        Button("Clear Search", systemImage: "xmark.circle.fill") {
                            viewModel.searchString = ""
                        }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                    }
                }
                // Close to a small control: caption text in a short, tight field.
                .font(.caption)
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .background(.quaternary, in: .rect(cornerRadius: 6, style: .continuous))

                RegistryResultCount(viewModel: viewModel)
            }
            .padding(EdgeInsets(top: 10, leading: 10, bottom: 5, trailing: 10))
        }
    }
}
