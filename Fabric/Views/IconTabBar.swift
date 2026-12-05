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
        .fixedSize(horizontal: false, vertical: true)
    }
}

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
