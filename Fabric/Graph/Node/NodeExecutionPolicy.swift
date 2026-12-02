//
//  NodeExecutionProtocol.swift
//  Fabric
//

extension Node
{
    /// When a node makes an evaluation's results available to downstream nodes.
    public enum ExecutionPolicy: String, Codable, Sendable
    {
        /// Makes this evaluation's results available before downstream nodes run.
        case synchronous
        
        /// Starts work without waiting for its results. Results become available
        /// during a later graph evaluation after completion.
        case asynchronous
    }
}

/// Opt-in execution policy for nodes that implement both synchronous and asynchronous work.
/// The property expresses the node's preference; execution behavior belongs to the node.
public protocol NodeExecutionPolicy: Node
{
    var executionPolicy: ExecutionPolicy { get set }
}
