//
//  SplatMaterialTests.swift
//  Fabric
//

import XCTest
@testable import Fabric
import Metal
import Satin
import simd

final class SplatMaterialTests: XCTestCase
{
    private func makeContext() throws -> Context
    {
        guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("No Metal device") }
        return Context(device: device, sampleCount: 1, colorPixelFormat: .bgra8Unorm, depthPixelFormat: .depth32Float)
    }

    private func value(_ material: Material, _ name: String) -> Int?
    {
        if let int = material.parameters.get(name, as: IntParameter.self) { return int.value }
        if let float = material.parameters.get(name, as: FloatParameter.self) { return Int(float.value) }
        return nil
    }

    /// The layout uniforms describe whatever was drawn last, so a decoded material resets them
    /// and draws nothing until its first draw's layout is read.
    func testDecodingResetsTheLayoutUniforms() throws
    {
        let context = try makeContext()
        let material = GaussianSplatMaterial(context: context)
        material.set("Valid", 1)
        material.set("Sh Degree", 3)

        let data = try JSONEncoder().encode(material)
        let decoder = JSONDecoder()
        decoder.userInfo[.satinContext] = context
        let decoded = try decoder.decode(GaussianSplatMaterial.self, from: data)

        XCTAssertEqual(value(decoded, "Valid") ?? 0, 0)
        XCTAssertEqual(value(decoded, "Sh Degree") ?? 0, 0)
    }

    /// The material finds every splat attribute by name, SH included, whatever order the Points
    /// declare them in.
    func testTheLayoutIsFoundByNameInAnyOrder() throws
    {
        let context = try makeContext()
        let published = try SplatPoints.publish(SplatScene(count: 4, shDegree: 3), device: context.device)
        let reversed = try Points(attributes: published.attributes.reversed().map { ($0.key, $0.attribute) },
                                  bounds: nil)

        var layouts: [SplatVertexLayout] = []
        for points in [published, reversed]
        {
            let geometry = Geometry(context: context, points: points, primitiveType: .point)
            layouts.append(SplatVertexLayout(locations: geometry.attributeLocations))
        }
        XCTAssertEqual(layouts[0], layouts[1])
        XCTAssertEqual(try layouts[0].splats.get(), .init(position: 12, color: 16, scale: 12, rotation: 16))
        XCTAssertEqual(try layouts[0].sh.get(), .init(degree: 3, half: true, stride: 15 * 6))
    }

    func testGeometryThatIsntSplatsDrawsNothing() throws
    {
        let context = try makeContext()
        let layout = SplatVertexLayout(locations: BoxGeometry(context: context).attributeLocations)
        XCTAssertThrowsError(try layout.splats.get())
    }
}
