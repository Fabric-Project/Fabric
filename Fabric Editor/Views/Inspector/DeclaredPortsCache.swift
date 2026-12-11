//
//  DeclaredPortsCache.swift
//  Fabric
//

import Fabric

/// The ports each node class declares, summarised the first time the Help tab
/// shows a registry entry of that class and kept for the inspector's life.
///
/// Reading a class's declared ports makes ports and parameters that no node
/// owns, so they are summarised once and let go. Not observable: filling it
/// while the Help tab draws must not ask the Help tab to draw again.
@MainActor final class DeclaredPortsCache
{
    struct PortLists
    {
        let inputs: [NodeHelpContext.PortSummary]
        let outputs: [NodeHelpContext.PortSummary]
    }

    private var portListsByNodeClass: [ObjectIdentifier: PortLists] = [:]

    func portLists(declaredBy nodeClass: Node.Type) -> PortLists
    {
        let nodeClassID = ObjectIdentifier(nodeClass)

        if let cachedPortLists = self.portListsByNodeClass[nodeClassID]
        {
            return cachedPortLists
        }

        let declaredPorts = nodeClass.registerPorts().map(\.port)

        let portLists = PortLists(inputs: declaredPorts.filter { $0.kind == .Inlet }.map(NodeHelpContext.PortSummary.init(port:)),
                                  outputs: declaredPorts.filter { $0.kind == .Outlet }.map(NodeHelpContext.PortSummary.init(port:)))

        self.portListsByNodeClass[nodeClassID] = portLists

        return portLists
    }
}
