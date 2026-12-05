import Foundation

struct NodeBrowserSection: Identifiable
{
    enum ID: Hashable
    {
        case nodeType(Node.NodeType)
        case plugin(String)
    }

    let id: ID
    let title: String
    let nodes: [NodeClassWrapper]

    static func filteredSections(from nodes: [NodeClassWrapper],
                                 pluginSectionNames: [String: String],
                                 typeGroup: Node.NodeTypeGroups,
                                 search: String) -> [Self]
    {
        let pluginNames = typeGroup == .All ? pluginSectionNames : [:]
        let matchingNodes = nodes.filter { search.isEmpty || $0.nodeName.localizedStandardContains(search) }
        let nodesBySection = Dictionary(grouping: matchingNodes) { node -> ID in
            if let pluginID = node.pluginBundleID, pluginNames[pluginID] != nil
            {
                return .plugin(pluginID)
            }

            return .nodeType(node.nodeType)
        }

        let typeSections = typeGroup.nodeTypes().map { (id: ID.nodeType($0), title: $0.description) }
        let pluginSections = pluginNames.sorted { first, second in
            let comparison = first.value.localizedStandardCompare(second.value)
            return comparison == .orderedSame ? first.key < second.key : comparison == .orderedAscending
        }.map { (id: ID.plugin($0.key), title: $0.value) }

        return (typeSections + pluginSections).compactMap { id, title in
            guard let nodes = nodesBySection[id] else { return nil }
            return Self(id: id, title: title, nodes: nodes)
        }
    }
}
