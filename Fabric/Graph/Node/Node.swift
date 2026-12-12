//
//  NodeProtocol.swift
//  v
//
//  Created by Anton Marini on 4/27/24.
//

import SwiftUI
import Metal
import Satin
import Combine
import UniformTypeIdentifiers


/// Runtime lifecycle of a GraphRenderer and of each Node it drives; never serialized with a graph.
public enum ExecutionState {
    case enabled
    case started
    case stopped
    case disabled
}

open class Node : Codable, Equatable, Identifiable, Hashable, Copyable, CustomDebugStringConvertible
{
    // The name this node type is registered and listed under (each subclass
    // overrides). Read it off an instance as `title`.
    open class var name: String {  fatalError("\(String(describing:self)) Must implement name") }

    // User interface organizing principle
    open class var nodeType:Node.NodeType { fatalError("\(String(describing:self)) Must implement nodeType") }

    // Execution mode value is used to determine when this node is evaluated
    open class var nodeExecutionMode: Node.ExecutionMode { fatalError("\(String(describing:self)) Must implement nodeExecutionMode") }

    // Execution mode value is used to determine when this node is evaluated
    open class var nodeTimeMode: Node.TimeMode {  fatalError("\(String(describing:self)) Must implement nodeTimeMode") }

    // User interface description
    open class var nodeDescription: String { fatalError("\(String(describing:self)) Must implement nodeDescription") }

    // Identifiable
    public let id:UUID

    // Runtime-only hint, validated by each renderer against its own planning entries.
    // This is neither serialized identity nor mutable execution state.
    internal final var executionPlanningSlot: Int = -1

    // Hashable
    public func hash(into hasher: inout Hasher)
    {
        hasher.combine(id)
    }

    // Equatable
    public static func == (lhs: Node, rhs: Node) -> Bool
    {
        return lhs.id == rhs.id
    }

    // The instance title. Most nodes use their registered type name; nodes
    // backed by instance-specific resources can override deriveTitle().
    final public var title : String
    {
        let derivedTitle = self.deriveTitle()
        return derivedTitle.isEmpty ? Self.name : derivedTitle
    }

    // Override when an instance has a more specific authoritative title than
    // its registered type name, e.g. a shader-backed BaseImageNode.
    open func deriveTitle() -> String { Self.name }

  
    // The resolved subtitle: the user's rename when present, otherwise the
    // node-generated description. Never empty or equal to the registered title.
    final public var subtitle: String?
    {
        let resolvedSubtitle = self.userName ?? self.deriveSubtitle()
        guard let resolvedSubtitle,
              !resolvedSubtitle.isEmpty,
              resolvedSubtitle != self.title
        else
        {
            return nil
        }
        return resolvedSubtitle
    }

    // Node-generated subtitle, e.g. Math Expression shows its expression.
    // Override where the node describes itself; nil for none. Raw: empty is
    // allowed here and reads as absence. Read `subtitle`, never this.
    open func deriveSubtitle() -> String? { nil }

    // What the node has to tell the person looking at it: Math Expression's
    // parse error, for one. Override where the node has something to report,
    // in any order; empty for nothing. Read `statuses` or `status`, never this.
    open func deriveStatuses() -> [NodeStatus] { [] }

    // The node's statuses, most severe first. The title row shows the first
    // one's glyph and lists them all on hover. Derived afresh on each read, so
    // read it once and hold what comes back.
    final public var statuses: [NodeStatus]
    {
        let derived = self.deriveStatuses()
        return derived.count > 1 ? derived.sorted(by: >) : derived
    }

    // The most severe of the node's statuses; nil for none.
    final public var status: NodeStatus? { self.deriveStatuses().max() }

    // User-supplied rename. Wins over the node-derived subtitle. Empty is
    // absence: a cleared rename must reveal the derived subtitle again.
    final public var userName: String?
    {
        didSet
        {
            if userName?.isEmpty == true { userName = nil }
            invalidatePresentation()
        }
    }
    
    // CustomDebugStringConvertible: the registered title and resolved subtitle.
    final public var debugDescription: String
    {
        guard let subtitle = self.subtitle else { return self.title }
        return "\(self.title) (\(subtitle))"
    }

    open var nodeType:NodeType
    {
        return Self.nodeType
    }

    open var nodeExecutionMode:ExecutionMode
    {
        return Self.nodeExecutionMode
    }
    
    public var nodeTimeMode: TimeMode
    {
        return Self.nodeTimeMode
    }

    public private(set) var context:Context

    public internal(set) weak var graph:Graph?

    // Method to register ports
    open class func registerPorts() -> [(name: String, port: Port)] { [] }
    // All port serilization, adding, removing and key value access goes through the port registry
    private let registry = PortRegistry()

    // Sadly this needs to be observed
    public let parameterGroup:ParameterGroup = ParameterGroup("Parameters", [])

    open var ports:[Port] { self.registry.all()   }
    private var cachedInputPorts: [Port]?
    private var cachedOutputPorts: [Port]?
    internal var deferredResultsBinding: GraphDeferredNodeBinding?
    public private(set) var inputNodes:[Node] = []
    public private(set) var outputNodes:[Node]  = []

    /// How a node answers the renderer's pull for one of its output ports.
    public enum PullResponse
    {
        /// Run this node this pass, after pulling the upstream nodes feeding
        /// these input ports.
        case evaluate(pulling: [Port])

        /// The requested output port is inactive (an unselected route): the
        /// node does not run for this pull and the port's consumers see a
        /// frozen value. The renderer still pulls the upstream nodes feeding
        /// `keepAlive` — the control inputs (Index, map) whose values let the
        /// node select a different route later. A node must never decline a
        /// nil requested port.
        case declined(keepAlive: [Port])
    }

    /// Answer a pull for `requestedOutputPort` (nil when the pull is not for a
    /// specific port, e.g. a consumer root). The default evaluates
    /// unconditionally, depending on every inlet; routing nodes override this
    /// to expose only their active branch's data/control dependencies, or to
    /// decline pulls for unselected outputs.
    open func respondToPull(requestedOutputPort: Port?) -> PullResponse { .evaluate(pulling: inputPorts()) }

    public var nodeSize:CGSize { self.computeNodeSize() }

    public var offset: CGSize = .zero
    {
        didSet { offsetSubject.send(offset) }
    }

    // Readable by Node subclasses (e.g. AudioSpectrumNode checks self.showSettings
    // to decide whether to compute visualisation data). Written by NodeViewModel.
    public internal(set) var showSettings: Bool = false

    // MARK: - Combine subjects for NodeViewModel sync

    /// Fires whenever offset changes so NodeViewModel can update its cached copy.
    internal let offsetSubject = CurrentValueSubject<CGSize, Never>(.zero)

    /// Fires whenever the port list changes (addDynamicPort / removePort).
    internal let portsChangedSubject = PassthroughSubject<Void, Never>()

    /// Fires whenever state feeding `title`, `subtitle` or `status` changes. Sent only by
    /// `invalidatePresentation()`; NodeViewModel subscribes and refreshes its observable title row mirrors.
    internal let subtitleSubject = PassthroughSubject<Void, Never>()

    /// Call whenever state feeding `deriveTitle()`, `deriveSubtitle()` or `deriveStatuses()` changes,
    /// from any thread, so the editor shows the new title row and statuses. Plugins and core nodes
    /// alike; it does nothing until a view shows the node.
    public final func invalidatePresentation()
    {
        subtitleSubject.send()
    }

    // Dirty Handling
    private var inputsAreDirty = true
    /// Nested execution defers cleanup until its enclosing graph finishes. Only nodes that
    /// actually ran may have their input changes consumed by that cleanup.
    internal var hasPendingExecutionCleanup = false
    /// Whether this processor needs another execution. Plugins may include pending owner-consumed
    /// results in this hook; markDirty()/markClean() still own the underlying input dirty flag.
    open var isDirty: Bool { inputsAreDirty }

    // Input Parameter update tracking:
    var inputParamCancellables: [AnyCancellable] = []


    // MARK: - Serialization and Init
    enum CodingKeys : String, CodingKey
    {
        case id
        case nodeOffset
        case ports

        case userName

        // Depreciated...
        case inputParameters
    }

    public required init(from decoder: any Decoder) throws
    {
        guard let decodeContext = decoder.context else
        {
            fatalError("Required Decode Context Not set")
        }
        
        self.context = decodeContext.documentContext
        self.graph = decodeContext.currentGraph

        let container = try decoder.container(keyedBy: CodingKeys.self)

        self.id = try container.decode(UUID.self, forKey: .id)
        self.offset = try container.decode(CGSize.self, forKey: .nodeOffset)
        // didSet does not fire during init; normalize the decoded rename here.
        let decodedUserName = try container.decodeIfPresent(String.self, forKey: .userName)
        self.userName = decodedUserName?.isEmpty == true ? nil : decodedUserName

        // Declare, then hydrate: the port set comes from the code — registerPorts
        // now, subclass rebuilds (strategy, route count, expression, shader) after
        // this initializer — and the document contributes only the state it owns,
        // applied per registry key as each port registers. Snapshot keys that
        // never match a declared or rebuilt port surface via
        // droppedPortStateKeys instead of resurrecting retired ports.
        let snaps = try container.decodeIfPresent([PortRegistry.Snapshot].self, forKey: .ports) ?? []
        self.portHydrationSession = PortHydrationSession(snapshots: snaps)

        let declared = Self.registerPorts()

        for d in declared
        {
            self.portHydrationSession?.hydrate(d.port, registryKey: d.name)
            self.registry.register(d.port, name: d.name, owner: self)
        }

        for port in self.registry.all()
        {
            if let param = port.parameter
            {
                self.parameterGroup.append(param)
            }
        }
        self.synchronizeParameters()

        for port in self.ports
        {
            port.node = self
        }
    }

    open func encode(to encoder:Encoder) throws
    {
        var container = encoder.container(keyedBy: CodingKeys.self)

        try container.encode(self.id, forKey: .id)
        try container.encode(self.offset, forKey: .nodeOffset)
        try container.encode(self.registry.encode(), forKey: .ports)
        try container.encodeIfPresent(self.userName, forKey: .userName)
        try self.settings?.encode(to: encoder)
    }

    public required init(context:Context)
    {
        self.id = UUID()
        self.context = context

        let declared = Self.registerPorts()
        for (name, p) in declared {
            self.registry.register(p, name: name, owner: self)
        }

        for port in self.registry.all()
        {
            if let param = port.parameter
            {
                self.parameterGroup.append(param)
            }
        }

        self.synchronizeParameters()

        for port in self.ports
        {
            port.node = self
        }
    }

    open class func initWithContext(context: Context) throws -> Node
    {
        self.init(context: context)
    }

    deinit
    {
        // Ports and parameter sinks reference this node unowned; clear both
        // before they can dangle. Subclass ports are still alive here.
        self.inputParamCancellables.forEach { $0.cancel() }
        for port in self.ports { port.node = nil }
    }


    // This function clears references to other nodes and node ports
    // removing any circular references allowing proper cleanup
    // This must is called by GraphRenderer.
    internal func teardown()
    {
        self.inputNodes.removeAll()
        self.outputNodes.removeAll()

        for port in self.ports
        {
            if let graph = self.graph {
                graph.disconnectAll(from: port)
            }
            port.teardown()
        }

        self.inputParamCancellables.forEach { $0.cancel() }
        self.inputParamCancellables.removeAll()
    }

    // MARK: - Ports

    // Convenience for subclasses: typed lookup (so computed props stay nice)
    public func port<T: Port>(named name: String, as type: T.Type = T.self) -> T
    {
        self.registry.port(named: name) as! T
    }

    // Convenience for subclasses: typed lookup (so computed props stay nice)
    public func findPort<T: Port>(named name: String, as type: T.Type = T.self) -> T?
    {
        self.registry.port(named: name) as? T
    }

    // MARK: - Port state hydration (declare-then-hydrate decode)

    /// The document's port state for the duration of decode; nil otherwise.
    /// Graph finalizes and clears it once node inits and their dynamic
    /// rebuilds are done, so ports added later in the node's life can never
    /// resurrect stale document state.
    private var portHydrationSession: PortHydrationSession?

    /// Registry keys from the document whose port state found no declared or
    /// rebuilt port to land on. Dropping that state is deliberate — the code
    /// owns the port set — but it is data loss, so Graph reports it after
    /// decode rather than discarding silently.
    internal var droppedPortStateKeys: [String] { self.portHydrationSession?.unconsumedKeys ?? [] }

    /// Registers the document's remaining port state as ports in their own
    /// right. A node whose source cannot rebuild its port set at decode time
    /// (an unparseable script, a shader that no longer compiles) would
    /// otherwise decode with none of the ports the document saved, taking
    /// every wire with them and making the loss permanent at the next save.
    /// The decoded instances carry their saved identity, value and published
    /// state, so a later successful rebuild reconciles against them by name
    /// and keeps the wires whose names and types still agree.
    ///
    /// Only ever does anything mid-decode, and must run inside the node's init
    /// path so Graph still sees the keys as adopted rather than dropped.
    internal func adoptRemainingSnapshotPortsAsFallback()
    {
        guard let session = self.portHydrationSession else { return }

        for (registryKey, port) in session.drainPendingSnapshots()
        {
            self.addDynamicPort(port, name: registryKey)
        }
    }

    /// Ends the decode-time hydration window, returning the registry keys
    /// whose state never found a port.
    internal func finalizePortHydration() -> [String]
    {
        let droppedKeys = self.droppedPortStateKeys
        self.portHydrationSession = nil
        return droppedKeys
    }

    // Dynamic add/remove (kept by serialization automatically)
    public func addDynamicPort(_ p: Port, name:String? = nil)
    {
        // Dynamic ports created after decode (rebuildPorts and friends) adopt
        // their persisted state here, before the registry indexes their id.
        self.portHydrationSession?.hydrate(p, registryKey: name ?? p.name)

        self.registry.addDynamic(p, owner: self, name:name)
        self.invalidatePortCaches()
        if let param = p.parameter
        {
            self.parameterGroup.append(param)
            self.synchronizeParameters()
        }

        self.graph?.markConnectionsChanged()
        self.portsChangedSubject.send()
        if p.published { self.publishingGraph?.portDidPublish(p) }
    }

    /// The graph this node is in, which the node's port edits tell of
    /// publishing changes. Nil for a decoded node whose graph is named but
    /// has not added it yet: addNode raises the events for its ports then.
    internal var publishingGraph: Graph?
    {
        self.graph.flatMap { $0.hasMember(self) ? $0 : nil }
    }

    /// The key the port is registered under: the declared or dynamic name, where
    /// the port's own `name` is what it displays.
    internal func registryKey(of port: Port) -> String?
    {
        self.registry.name(of: port)
    }

    public func removePort(_ p: Port)
    {
        self.remove(p, raisingEvents: true)
    }

    /// Removes `p` from this node. With `raisingEvents` false the caller tells
    /// the graph itself, as replacePort does through port(_:wasReplacedBy:).
    private func remove(_ p: Port, raisingEvents: Bool)
    {
        let publishingGraph = raisingEvents && p.published ? self.publishingGraph : nil
        publishingGraph?.portWillUnpublish(p)
        self.portHydrationSession?.relinquish(p)

        self.registry.remove(p)
        self.invalidatePortCaches()
        if let param = p.parameter
        {
            self.parameterGroup.remove(param)
            self.synchronizeParameters()
        }

        self.graph?.markConnectionsChanged()
        self.portsChangedSubject.send()
        publishingGraph?.rebuildPublishedParameterGroup()
    }

    /// Puts `replacement` where `existing` was, under the same registry key,
    /// carrying the published state across and reconnecting every wire the new
    /// port still accepts. The caller builds `replacement` on `existing.id`, so
    /// proxies and views follow it. The old port's value does not carry: it
    /// cannot convert across types, and the replacement rests at its own default.
    public func replacePort(_ existing: Port, with replacement: Port)
    {
        let registryName = self.registryKey(of: existing) ?? existing.name
        let (published, publishedName) = (existing.published, existing.publishedName)
        replacement.node = self
        self.graph?.rebindWires(from: existing, to: replacement)

        // port(_:wasReplacedBy:) below moves the proxy, so neither edit here
        // raises an event: `existing` is removed silently, and `replacement`
        // registers unpublished whatever it was built with.
        self.remove(existing, raisingEvents: false)
        replacement.setPublishing(false, name: publishedName)
        self.addDynamicPort(replacement, name: registryName)
        // The wires were rebound while `existing` was still the registered port.
        self.recalculateConnectedNodes()
        self.updateConnectionTopology()

        // The published name is kept whether or not the port is published.
        replacement.setPublishing(published, name: publishedName)
        if published
        {
            self.publishingGraph?.port(existing, wasReplacedBy: replacement)
        }
    }

    /// The rebuild step for one port: a port of the wanted type and name is left alone;
    /// one of another type or name is replaced (see `Node.replacePort`) by a fresh port
    /// of the wanted type on the same id, since a port's name can't change in place; a
    /// missing port is added.
    public func addOrReplaceDynamicPortPreservingIdentity(name registryName: String,
                                                          displayName: String,
                                                          portType: PortType,
                                                          kind: PortKind,
                                                          description: String)
    {
        if let existing: Port = findPort(named: registryName), existing.portType != portType || existing.name != displayName
        {
            replacePort(existing, with: portType.makeFreshPort(name: displayName,
                                                                kind: kind,
                                                                description: description,
                                                                id: existing.id))
        }

        if findPort(named: registryName) == nil
        {
            addDynamicPort(
                portType.makeFreshPort(
                    name: displayName,
                    kind: kind,
                    description: description
                ),
                name: registryName
            )
        }
    }

    internal func replaceParameterOfPort(_ port:Port, withParam param:(any Parameter))
    {
        // Remove existing param from group
        if let existingParam = port.parameter
        {
            self.parameterGroup.remove(existingParam)
        }

        // Add new param to group
        self.parameterGroup.append(param)

        port.parameter = param
        self.synchronizeParameters()
    }

    /// Reorders registered ports without changing their identities or connections.
    public func reorderPorts(_ reordered: [Port])
    {
        self.registry.reorder(reordered)
        self.invalidatePortCaches()
    }

    public func inputPorts() -> [Port]
    {
        if let cachedInputPorts {
            return cachedInputPorts
        }

        let inputPorts = self.ports.filter { $0.kind == .Inlet }
        self.cachedInputPorts = inputPorts
        return inputPorts
    }

    public func outputPorts() -> [Port]
    {
        if let cachedOutputPorts {
            return cachedOutputPorts
        }

        let outputPorts = self.ports.filter { $0.kind == .Outlet }
        self.cachedOutputPorts = outputPorts
        return outputPorts
    }

    internal func invalidatePortCaches()
    {
        retireDeferredResults()
        self.cachedInputPorts = nil
        self.cachedOutputPorts = nil
    }

    internal func publishedPorts() -> [Port]
    {
        return self.ports.filter(\.published)
    }

    internal func publishedInputPorts() -> [Port]
    {
        return self.inputPorts().filter(\.published)
    }

    internal func publishedOutputPorts() -> [Port]
    {
        return self.outputPorts().filter(\.published)
    }

    // MARK: - Connections

    internal func didConnectToNode(_ node: Node)
    {
        self.recalculateConnectedNodes()
    }

    internal func didDisconnectFromNode(_ node: Node)
    {
        self.recalculateConnectedNodes()
    }

    internal func recalculateConnectedNodes()
    {
        self.inputNodes = calcInputNodes()
        self.outputNodes = calcOutputNodes()
    }

    private func calcInputNodes() -> [Node]
    {
        let nodeInputs = self.ports.filter( { $0.kind == .Inlet } )
        let inputNodes = nodeInputs.compactMap { $0.connectedPorts.compactMap(\.node) }.flatMap(\.self)

        return inputNodes
    }

    private func calcOutputNodes() -> [Node]
    {
        let nodeOutputs = self.ports.filter( { $0.kind == .Outlet } )
        let outputNodes = nodeOutputs.compactMap { $0.connectedPorts.compactMap(\.node) }.flatMap(\.self)

        return outputNodes
    }

    public func markClean()
    {
        inputsAreDirty = false
        hasPendingExecutionCleanup = false

        // See https://github.com/Fabric-Project/Fabric/issues/41
        for port in ports
        {
            port.valueDidChange = false
        }
    }

    public func markDirty()
    {
        inputsAreDirty = true
    }

    /// Rebuild dirty notifications when the parameter/port structure changes.
    /// Parameters observed by this node's ports already invalidate it; standalone
    /// and proxy parameters still need a Node subscription.
    public func synchronizeParameters()
    {
        self.inputParamCancellables.forEach { $0.cancel() }
        self.inputParamCancellables.removeAll(keepingCapacity: true)

        let ports = self.ports
        for parameter in self.parameterGroup.params
        {
            let observedByPort = ports.contains { port in
                guard let observingPort = port as? any NodeInvalidatingParameterPort,
                      observingPort.observedParameter === parameter
                else { return false }
                return port.node === self
            }
            if observedByPort { continue }

            let cancellable = self.makeCancelable(parameter: parameter)
            self.inputParamCancellables.append(cancellable)
        }
    }

    private func makeCancelable(parameter: some Parameter) -> AnyCancellable
    {
        // Unowned: this node owns the subscription and cancels it in deinit.
        let cancellable = parameter.valuePublisher.sink { [unowned self] _ in
            self.markDirty()
        }

        return cancellable
    }

    open func updateConnectionTopology()
    {
    }

    // MARK: - Execution

    /// Overrides must call super after successful work. Stopped nodes remain enabled.
    /// A throwing callback leaves the state at its last completed transition.
    public private(set) var executionState: ExecutionState = .disabled

    open func startExecution(renderer:GraphRenderer) throws { executionState = .started }
    /// Cancel obsolete asynchronous publications without releasing submitted GPU resources.
    public func cancelPendingCompletions() { deferredResultsBinding?.invalidate() }

    open func stopExecution(renderer:GraphRenderer) throws {
        retireDeferredResults()
        executionState = .stopped
    }

    open func enableExecution(renderer:GraphRenderer) throws {
        executionState = .enabled
    }
    open func disableExecution(renderer:GraphRenderer) throws {
        retireDeferredResults()
        executionState = .disabled
    }

    /// Drops in-flight results and their storage. The renderer also calls this before stopping or
    /// disabling a node, so a subclass callback that throws before reaching super cannot skip it.
    internal func retireDeferredResults() {
        deferredResultsBinding?.retire()
        deferredResultsBinding = nil
    }

    open func execute(renderer:GraphRenderer,
                      executionInfo:GraphExecutionInfo,
                      renderPassDescriptor: MTLRenderPassDescriptor,
                      commandBuffer: MTLCommandBuffer) throws { }

    open func resize(size: (width: Float, height: Float), scaleFactor: Float) { }

    // MARK: - Node Settings

    public enum SettingsViewSize
    {
        case Mini
        case Small
        case Medium
        case Large
        case Custom(size:CGSize)

        func size() -> CGSize
        {
            switch self
            {
            case .Mini:
                return CGSize(width: 300, height: 100)
            case .Small:
                return CGSize(width: 300, height: 200)
            case .Medium:
                return CGSize(width: 400, height: 300)
            case .Large:
                return CGSize(width: 500, height: 400)
            case .Custom(size: let size):
                return size
            }
        }

    }

    open func providesSettingsView() -> Bool
    {
        return false
    }

    open func settingsView() -> AnyView
    {
        AnyView(EmptyView())
    }

    open var settingsSize:SettingsViewSize { .Small }

    /// Whether the settings panel scrolls the settings view when it outgrows the panel. Override
    /// with false for a view that fills the panel or scrolls itself, such as a code editor: in a
    /// scroller it would shrink to its natural height.
    open var settingsViewScrolls: Bool { true }

    /// The node's settings, nil for a node without. See NodeSettings.
    open var settings: (any NodeSettings)? { nil }

    /// Override only; setSettings(_:) and init(context:settings:) call it.
    /// Brings the node, its ports included, to `settings`. A port whose
    /// registry key survives the change keeps its identity. A subclass takes
    /// its own type out of the existential, treats a value of any other type
    /// as no change, and calls super with the same value.
    ///
    /// Threads: called on the thread that edits the graph, which a host can
    /// keep off main, and on the render thread as a NumericTypeAgnosticNode
    /// specialises from execute(). A node whose settings reach main-thread
    /// state waits for main, so it is applied only from main. A change reaches
    /// an open settings view's model through performOnMainAsync, from the
    /// observer of the stored setting.
    open func apply(_ settings: any NodeSettings)
    {
    }

    /// The one way a node's settings change: from a settings view, the
    /// procedural API and undo. Brings the node to `settings` unless it holds
    /// them already; a value of another node's settings type is no change.
    public final func setSettings(_ settings: any NodeSettings)
    {
        guard let current = self.settings,
              type(of: current) == type(of: settings),
              !current.isEqual(to: settings)
        else { return }
        self.apply(settings)
        self.recordSettingsChange(from: current)
    }

    /// Override only; setSettings(_:) calls it after apply(_:), with the value
    /// the node held before. A subclass registers the undo step for the
    /// change here, not in apply(_:), which undo itself goes through.
    ///
    /// Temporary. It carries the one settings undo step that predates
    /// NodeSettings, StrategyNode's, until undo records every settings change
    /// around setSettings(_:); that rework removes this hook and its override.
    open func recordSettingsChange(from previous: any NodeSettings)
    {
    }

    // MARK: - Helpers

    func computeNodeSize() -> CGSize
    {
        let inputPorts = self.inputPorts()
        let outputPorts = self.outputPorts()
        
        let longestInputPortTitle = inputPorts.reduce(into: "") { maxTitle, port in
            maxTitle = (maxTitle.count > port.displayName.count) ? maxTitle : port.displayName
        }

        let longestOutputPortTitle = outputPorts.reduce(into: "") { maxTitle, port in
            maxTitle = (maxTitle.count > port.displayName.count) ? maxTitle : port.displayName
        }

        let horizontalMax = max(inputPorts.count, outputPorts.count)

        let height:CGFloat = 40 + (CGFloat(horizontalMax) * 25)

        // heuristic to choose width without calculating pixel values from rendering a string
        let width:CGFloat = 20.0 + (6.0 * CGFloat(longestOutputPortTitle.count + longestInputPortTitle.count))

        return CGSize(width: max(width, 150), height: max(height, 60) )
    }

}

/// Nodes that are constructed from a file (e.g. Metal shader effect nodes),
/// or accept a user-dropped file via a file-path parameter port. Conformers
/// declare which UTTypes they handle and receive the URL after normal
/// construction via ``setFileURL(_:)``.
///
/// For conformers that expose a user-editable file-path parameter, decoding
/// restores the saved reference but does not load it. Runtime assets load
/// during execution, so a missing or invalid external file cannot prevent the
/// node itself from deserializing.
public protocol NodeFileLoadingProtocol : Node
{
    init(context:Context, fileURL:URL) throws
    func setFileURL(_ url: URL)

    static var supportedContentTypes: [UTType] { get }
}

public extension NodeFileLoadingProtocol
{
    /// Consume a picker URL during changed-input handling, outside parameter
    /// publisher delivery. Connected inputs and unfinished text paths stay as-is;
    /// the graph also normalizes file references when saving.
    func normalizeFileReference(_ port: ParameterPort<String>)
    {
        guard port.connectedOutlets.isEmpty,
              let directoryURL = self.graph?.fileReferenceBaseURL,
              let reference = port.value, reference.hasPrefix("file://"),
              let url = URL(fileReference: reference, relativeTo: directoryURL)
        else { return }

        let relativeReference = url.fileReference(relativeTo: directoryURL)
        if reference != relativeReference
        {
            port.value = relativeReference
        }
    }

    /// A file that ships inside the package bundle is persisted by its path
    /// below the bundle's resource root, not its URL: the bundle sits somewhere
    /// different on every machine and in every build, so an absolute path would
    /// bind the document to the machine that wrote it. Nil for a URL outside
    /// the bundle, which has no bundle-relative spelling — the encode site
    /// decides what such a file persists as.
    static func bundleRelativeResourcePath(for url: URL) -> String?
    {
        guard let resourceRoot = Bundle.module.resourceURL else { return nil }

        let base = resourceRoot.absoluteURL.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        let full = url.absoluteURL.standardizedFileURL.resolvingSymlinksInPath().pathComponents

        guard full.count > base.count, full.starts(with: base) else { return nil }

        return full.dropFirst(base.count).joined(separator: "/")
    }

    static func resolveBundleResource(path: String) -> URL?
    {
        Bundle.module.resourceURL?.absoluteURL.appending(path: path)
    }
}
