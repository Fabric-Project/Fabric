import Testing
import Foundation
import Metal
@testable import Fabric
import Satin

/// The passthrough nodes a port makes (`PortType.parameterNodeClass`), for every kind of port: a
/// graph holding them saves and opens with their ports and connections as they were.
///
/// Every node Fabric can create must save and open. A graph saves a node by its plugin registration,
/// so every class the app instantiates must be registered: the node library, file drops and subgraph
/// embedding all take their classes from the registry, and this suite holds the one other source,
/// `parameterNodeClass`, to it. `NodePortRoundTripContractTests` round-trips every registered class.
@Suite("Passthroughs save and open", .serialized)
struct PassThroughSerializationTests
{
    private func makeContext() -> Context?
    {
        guard let device = MTLCreateSystemDefaultDevice() else { return nil }
        return Context(device: device, sampleCount: 1, colorPixelFormat: .bgra8Unorm)
    }

    private static let leaves: [PortType] = [.Bool, .Int, .Float, .String, .Vector2, .Vector3, .Vector4, .Color,
                                             .Quaternion, .Transform, .Geometry, .Material, .Image, .Points]

    /// Every type a passthrough can be made for: values, arrays and dictionaries of each, nested ones
    /// that box as PortValue, and streams.
    private static let portTypes: [PortType] = leaves
        + leaves.map { PortType.Array(portType: $0) }
        + leaves.map { PortType.Dictionary(valueType: $0) }
        + [PortType.Array(portType: .Array(portType: .Float)), .Dictionary(valueType: .Array(portType: .Float))]
        + [PortType.Float, .Int, .Vector2, .Vector3, .Vector4, .Quaternion].map { PortType.Stream(elementType: $0) }

    @Test("Every passthrough a port can make is registered, so it can be saved", arguments: portTypes)
    func passThroughIsRegistered(portType: PortType) throws
    {
        let nodeClass = try #require(portType.parameterNodeClass)
        #expect(try NodeRegistry.shared.qualifiedNodeID(for: nodeClass) != nil, "\(nodeClass)")
    }

    @Test("A graph of connected passthroughs saves and opens unchanged", arguments: portTypes)
    func passThroughRoundTrips(portType: PortType) throws
    {
        guard let context = makeContext() else { return }
        let nodeClass = try #require(portType.parameterNodeClass)

        let graph = Graph(context: context)
        let source = nodeClass.init(context: context)
        let target = nodeClass.init(context: context)
        graph.addNode(source)
        graph.addNode(target)
        let output: Fabric.Port = try #require(source.findPort(named: "output"))
        let input: Fabric.Port = try #require(target.findPort(named: "input"))
        let connection = try #require(graph.connect(output, to: input))

        let decoder = JSONDecoder()
        decoder.context = DecoderContext(documentContext: context)
        let reopened = try decoder.decode(Graph.self, from: try JSONEncoder().encode(graph))

        for original in [source, target]
        {
            let node = try #require(reopened.node(forID: original.id), "\(nodeClass) opens")
            #expect(ObjectIdentifier(type(of: node)) == ObjectIdentifier(nodeClass))
            for name in ["input", "output"]
            {
                let before: Fabric.Port = try #require(original.findPort(named: name))
                let after: Fabric.Port = try #require(node.findPort(named: name))
                #expect(after.id == before.id)
                #expect(after.portType == before.portType)
            }
        }
        let reopenedTarget = try #require(reopened.node(forID: target.id))
        let reopenedInput: Fabric.Port = try #require(reopenedTarget.findPort(named: "input"))
        #expect(reopenedInput.connections.contains { $0.outletPortID == connection.outletPortID && $0.inletPortID == connection.inletPortID },
                "the connection between them survives")
    }
}
