//
//  SecondaryIconTabBar.swift
//  Fabric
//

import SwiftUI

public struct SecondaryIconTabBar<Content: View>: View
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
            Spacer()
            
            ScrollView(.horizontal)
            {
                HStack
                {
                    Spacer()
                    content
                    Spacer()
                }
            }
            .scrollIndicators(.hidden)
            .defaultScrollAnchor(.center, for: .alignment)
            .defaultScrollAnchor(.leading, for: .initialOffset)

            Spacer()
            
            Divider()
        }
        .frame(height:33)
        .fixedSize(horizontal: false, vertical: true)
    }
}
