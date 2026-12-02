import Testing
import Foundation
@testable import Fabric
import Satin

/// A material node's Shadow Alpha input: what shape its material's shadow takes.
@Suite("Material shadow alpha", .serialized)
struct MaterialShadowAlphaTests
{
    @Test("Automatic is Hashed with Alpha blending, Cutoff for disc and image points, Opaque otherwise")
    func automaticFollowsBlendingAndSprite() throws
    {
        let harness = try #require(GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16))
        let node = BasicColorMaterialNode(context: harness.context)
        #expect(node.inputShadowAlpha.value == "Automatic")
        _ = node.evaluate(material: node.material, atTime: 0)
        #expect(node.material.shadowAlpha == .opaque)

        node.setSettings(MaterialSettings(pointSprite: .disc))
        _ = node.evaluate(material: node.material, atTime: 0)
        #expect(node.material.shadowAlpha == .cutoff(0.5))

        node.setSettings(MaterialSettings(pointSprite: .square))
        _ = node.evaluate(material: node.material, atTime: 0)
        #expect(node.material.shadowAlpha == .opaque, "square points cast as the GPU draws them")

        node.inputBlending.value = "Alpha"
        _ = node.evaluate(material: node.material, atTime: 0)
        #expect(node.material.shadowAlpha == .hashed)
    }

    @Test("A chosen Shadow Alpha holds whatever the blending, and Cutoff takes its value")
    func chosenModes() throws
    {
        let harness = try #require(GraphExecutionTestHarness(renderWidth: 16, renderHeight: 16))
        let node = BasicColorMaterialNode(context: harness.context)
        node.inputBlending.value = "Alpha"

        node.inputShadowAlpha.value = "Opaque"
        _ = node.evaluate(material: node.material, atTime: 0)
        #expect(node.material.shadowAlpha == .opaque)

        node.inputShadowAlpha.value = "Cutoff"
        node.inputShadowAlphaCutoff.value = 0.3
        _ = node.evaluate(material: node.material, atTime: 0)
        #expect(node.material.shadowAlpha == .cutoff(0.3))

        node.inputShadowAlpha.value = "Hashed"
        node.inputBlending.value = "Disabled"
        _ = node.evaluate(material: node.material, atTime: 0)
        #expect(node.material.shadowAlpha == .hashed)
    }
}
