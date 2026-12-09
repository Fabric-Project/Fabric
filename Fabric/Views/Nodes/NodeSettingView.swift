//
//  NodeSettingView.swift
//  Fabric
//

import SwiftUI

/// The standard chrome wrapper shown around a node's custom settings view.
/// Displays the node's type name as a header, a close button, and delegates the
/// content to NodeViewModel.settingsView().
struct NodeSettingView: View
{
    @Bindable var nodeViewModel: NodeViewModel

    var body: some View
    {
        let size = nodeViewModel.settingsSize.size()

        VStack(alignment: .center)
        {
            HStack()
            {
                Text("\(nodeViewModel.title) Settings")
                    .lineLimit(1)
                    .bold()

                Spacer()

                Button("Close", systemImage: "x.circle") {
                    nodeViewModel.showSettings = false
                }
            }

            if nodeViewModel.providesSettingsView()
            {
                let settingsView = nodeViewModel.settingsView()

                // The title and Close stay put; only the node's view scrolls.
                if nodeViewModel.settingsViewScrolls
                {
                    // A scroll view proposes no height, so a view that fills
                    // what it is given (a plot, a canvas) would shrink to its
                    // ideal height inside one. Show the view unscrolled, filling
                    // the panel, whenever it fits; scroll only when it does not.
                    ViewThatFits(in: .vertical)
                    {
                        // First choice view - no need for scroller
                        settingsView
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

                        // Second choice view
                        ScrollView(.vertical)
                        {
                            settingsView
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .scrollBounceBehavior(.basedOnSize)
                    }
                }
                else
                {
                    Spacer()
                    settingsView
                }
            }
            else
            {
                Spacer()
            }
        }
        .font(.system(size: 10))
        .controlSize(.small)
        .padding()
        .frame(width: size.width, height: size.height)
        .clipShape(
            RoundedRectangle(cornerRadius: 4)
        )
    }
}
