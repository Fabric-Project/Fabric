//
//  NodeExecutionProtocol.swift
//  Fabric
//

import Satin

extension Node
{
    /// When a node makes an evaluation's results available to downstream nodes.
    public enum ExecutionPolicy: String, Codable, Sendable, CaseIterable
    {
        /// Makes this evaluation's results available before downstream nodes run.
        case synchronous
        
        /// Starts work without waiting for its results. Results become available
        /// during a later graph evaluation after completion.
        case asynchronous
    }
}

extension Node.ExecutionPolicy
{
    /// What an Execution Policy input shows.
    public var label: String
    {
        switch self
        {
        case .synchronous: return "Synchronous"
        case .asynchronous: return "Asynchronous"
        }
    }

    /// The policy an Execution Policy input's value names: synchronous for any other value.
    public init(label: String?)
    {
        self = label == Node.ExecutionPolicy.asynchronous.label ? .asynchronous : .synchronous
    }

    /// The Execution Policy input every node that reads results back from the GPU takes, so the
    /// choice looks and saves the same everywhere: Synchronous waits for the GPU in the same
    /// evaluation; Asynchronous sends the result in a later one, once the GPU is done. Stream and
    /// Points readbacks start Asynchronous, so a new node never stalls the frame on the GPU.
    public static func parameterPort(_ description: String, startingWith initialPolicy: Node.ExecutionPolicy) -> ParameterPort<String>
    {
        ParameterPort(parameter: StringParameter("Execution Policy", initialPolicy.label,
                                                 Node.ExecutionPolicy.allCases.map(\.label), .dropdown, description))
    }
}

/// Opt-in execution policy for nodes that implement both synchronous and asynchronous work.
/// The property expresses the node's preference; execution behavior belongs to the node.
public protocol NodeExecutionPolicy: Node
{
    var executionPolicy: ExecutionPolicy { get set }
}
