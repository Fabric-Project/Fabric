//
//  IconTabBar.swift
//  Fabric
//

import SwiftUI

/// The strip of icon tabs heading a sidebar or the inspector, between
/// dividers. The registry and the inspector put their own tabs in it, so the
/// two share a look without sharing content.
public struct IconTabBar<Content: View>: View
{
    private let content: Content

    public init(@ViewBuilder content: () -> Content)
    {
        self.content = content()
    }

    public var body: some View
    {
        VStack(spacing: 0)
        {
            Divider()

            Spacer()

            HStack
            {
                    Spacer()
                    
                    content
                    
                    Spacer()
            }

            Spacer()

            Divider()
        }
        .frame(height:33)
        .fixedSize(horizontal: false, vertical: true)
    }
}
