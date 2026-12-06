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
//        VStack(spacing: 0)
//        {
//            Spacer()
//
//            ScrollView(.horizontal)
//            {
//                Spacer()
//                
//                content
//                
//                Spacer()
//            }
//
//            Spacer()
//
//            Divider()
//        }
//        .fixedSize(horizontal: false, vertical: true)
        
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
            
            Spacer()
            
            Divider()
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}
