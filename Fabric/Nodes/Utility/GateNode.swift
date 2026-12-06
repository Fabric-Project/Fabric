//
//  GateNode.swift
//  Fabric
//

import Metal

public final class GateNode: RoutingNode
{
    override public class var name: String { "Gate" }
    override public class var nodeType: Node.NodeType { .Parameter(parameterType: .Router) }
    override public class var nodeExecutionMode: Node.ExecutionMode { .Processor }
    override public class var nodeTimeMode: Node.TimeMode { .None }
    override public class var nodeDescription: String { "Routes one input to one selected output. Inverse of Switch. Only the selected output branch is evaluated; consumers of unselected branches will see the value freeze." }

    private static let inputPortName = "input"
    private var activeRouteIndex: Int?

    private static func outputPortName(_ index: Int) -> String
    {
        "output\(index)"
    }

    public var input: Port { port(named: Self.inputPortName) }

    public override func respondToPull(requestedOutputPort: Port?) -> Node.PullResponse
    {
        if let requestedOutputPort, requestedOutputPort.id != selectedOutputPort()?.id
        {
            // Unselected branch: nothing to contribute, but a connected Index
            // must keep updating so the gate can switch routes.
            return .declined(keepAlive: [inputIndex])
        }

        return .evaluate(pulling: [inputIndex, input])
    }

    public override func rebuildPorts(forStrategy strategy: (any NodeStrategyOption)?)
    {
        super.rebuildPorts(forStrategy: strategy)
        let portType = (strategy as? PortType) ?? .Virtual

        addOrReplaceDynamicPortPreservingIdentity(name: Self.inputPortName,
                                                  displayName: "Input",
                                                  portType: portType,
                                                  kind: .Inlet,
                                                  description: "Value to route")

        for index in 0..<routeCount
        {
            addOrReplaceDynamicPortPreservingIdentity(name: Self.outputPortName(index),
                                                      displayName: "Output \(index)",
                                                      portType: portType,
                                                      kind: .Outlet,
                                                      description: "Value when route \(index) is selected")
        }

        removeRoutingPortsAboveRouteCount(named: Self.outputPortName)

        let orderedPortNames = ["inputIndex", Self.inputPortName] + (0..<routeCount).map(Self.outputPortName)
        applyPortOrder(orderedPortNames)
    }

    override public func execute(renderer: GraphRenderer,
                                 executionInfo: GraphExecutionInfo,
                                 renderPassDescriptor: MTLRenderPassDescriptor,
                                 commandBuffer: MTLCommandBuffer)
    throws
    {
        selectedOutputPort()?.sendBoxed(input.snapshotValue(), force: true)
    }

    private func selectedOutputPort() -> Port?
    {
        findPort(named: Self.outputPortName(selectedRouteIndex()))
    }

    public override func updateConnectionTopology()
    {
        graph?.setConnections(from: inputIndex, active: true)
        let input: Port? = findPort(named: Self.inputPortName)
        if let input
        {
            graph?.setConnections(from: input, active: true)
        }

        let routeIndex = selectedRouteIndex()
        guard activeRouteIndex != routeIndex else { return }

        activeRouteIndex = routeIndex
        graph?.markExecutionTopologyChanged()
    }
}
