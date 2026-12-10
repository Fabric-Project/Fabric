//
//  NodeHelpContext+Source.swift
//  Fabric
//

import Foundation

extension NodeHelpContext
{
    /// Where the node comes from: its plugin, and the file a file-backed node
    /// (such as a shader effect) is made from.
    public struct Source: Equatable
    {
        public let pluginID: String
        public let pluginName: String
        public let pluginVersion: String?
        public let pluginAuthor: String?
        public let fileName: String?
    }
}
