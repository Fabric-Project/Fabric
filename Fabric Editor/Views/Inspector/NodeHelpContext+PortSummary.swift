//
//  NodeHelpContext+PortSummary.swift
//  Fabric
//

import Foundation
import Fabric

extension NodeHelpContext
{
    /// One port of a canvas node, as the Help tab lists it: its name, its type
    /// and its description. A copy of the port's words, not the port, so the
    /// help keeps no port alive.
    public struct PortSummary: Equatable, Identifiable
    {
        public let id: UUID
        public let name: String
        public let typeName: String
        public let portDescription: String

        init(port: Fabric.Port)
        {
            self.id = port.id
            self.name = port.displayName
            self.typeName = port.portType.rawValue
            self.portDescription = port.portDescription
        }
    }
}
