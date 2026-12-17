//
//  DMXNodeSupport.swift
//  Fabric
//
//  What DMX Output and DMX Input share: the address ports, and the node's
//  subtitle and status, kept under a lock because the editor reads them on
//  main while execute writes them on the render thread.
//

import Foundation
import Satin
import Synchronization

enum DMXAddressPorts
{
    static func ports(universeHelp: String) -> [(name: String, port: Port)]
    {
        [
            ("inputProtocol", ParameterPort(parameter: StringParameter("Protocol", DMXProtocol.artNet.rawValue, DMXProtocol.allCases.map(\.rawValue), .dropdown, "Art-Net (UDP 6454) or sACN / E1.31 (UDP 5568): whichever the lighting node or desk uses"))),
            ("inputNet", ParameterPort(parameter: IntParameter("Net", 0, 0, 127, .inputfield, "Art-Net Net (0–127), the first number of Net:Sub-Net:Universe. Ignored by sACN"))),
            ("inputSubNet", ParameterPort(parameter: IntParameter("Sub-Net", 0, 0, 15, .inputfield, "Art-Net Sub-Net (0–15), the middle number of Net:Sub-Net:Universe. Ignored by sACN"))),
            ("inputUniverse", ParameterPort(parameter: IntParameter("Universe", 0, 0, 63999, .inputfield, universeHelp))),
        ]
    }

    static func address(of node: Node) -> DMXAddress
    {
        DMXAddress(dmxProtocol: DMXProtocol(rawValue: node.port(named: "inputProtocol", as: ParameterPort<String>.self).value ?? "") ?? .artNet,
                   net: node.port(named: "inputNet", as: ParameterPort<Int>.self).value ?? 0,
                   subNet: node.port(named: "inputSubNet", as: ParameterPort<Int>.self).value ?? 0,
                   universe: node.port(named: "inputUniverse", as: ParameterPort<Int>.self).value ?? 0)
    }
}

/// A node's subtitle and status. `update` says whether either changed, so
/// the node calls invalidatePresentation() only then.
final class DMXPresentation: Sendable
{
    private struct State: Sendable
    {
        var subtitle: String? = nil
        var status: NodeStatus? = nil
    }

    private let state = Mutex(State())

    var subtitle: String? { self.state.withLock { $0.subtitle } }
    var statuses: [NodeStatus] { self.state.withLock { $0.status.map { [$0] } ?? [] } }

    func update(subtitle: String?, status: NodeStatus?) -> Bool
    {
        self.state.withLock { state in
            guard state.subtitle != subtitle || state.status != status else { return false }
            state.subtitle = subtitle
            state.status = status
            return true
        }
    }
}
