import Testing
@testable import Fabric

struct NodeBrowserSectionTests
{
    @Test("Plug-in sections use bundle IDs and honor search and type filters")
    func pluginSections()
    {
        let firstPlugin = "example.first"
        let secondPlugin = "example.second"
        let camera = NodeClassWrapper(nodeClass: PerspectiveCameraNode.self, pluginBundleID: firstPlugin)
        let controls = NodeClassWrapper(nodeClass: JavaScriptNode.self, nodeName: "Motion Controls", pluginBundleID: firstPlugin)
        let utility = NodeClassWrapper(nodeClass: JavaScriptNode.self, nodeName: "Other Utility", pluginBundleID: secondPlugin)
        let ungrouped = NodeClassWrapper(nodeClass: JavaScriptNode.self, pluginBundleID: "example.ungrouped")
        let nodes = [camera, controls, utility, ungrouped]
        let pluginNames = [secondPlugin: "Motion Tools", firstPlugin: "Motion Tools"]

        let all = NodeBrowserSection.filteredSections(from: nodes, pluginSectionNames: pluginNames, typeGroup: .All, search: "")
        #expect(all.map(\.id) == [.nodeType(.Utility), .plugin(firstPlugin), .plugin(secondPlugin)])
        #expect(all.map(\.title) == ["Utility", "Motion Tools", "Motion Tools"])
        #expect(all.map { $0.nodes.map(\.id) } == [[ungrouped.id], [camera.id, controls.id], [utility.id]])

        let search = NodeBrowserSection.filteredSections(from: nodes, pluginSectionNames: pluginNames, typeGroup: .All, search: "controls")
        #expect(search.map(\.id) == [.plugin(firstPlugin)])
        #expect(search.flatMap(\.nodes).map(\.id) == [controls.id])

        let utilities = NodeBrowserSection.filteredSections(from: nodes, pluginSectionNames: pluginNames, typeGroup: .Utility, search: "")
        #expect(utilities.map(\.id) == [.nodeType(.Utility)])
        #expect(utilities.flatMap(\.nodes).map(\.id) == [controls.id, utility.id, ungrouped.id])
    }
}
