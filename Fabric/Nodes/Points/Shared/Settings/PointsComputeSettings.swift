//
//  PointsComputeSettings.swift
//  Fabric
//

import Foundation
import Satin

/// The attributes a Points Compute node writes and the function that writes them.
public struct PointsComputeSettings: NodeSettings
{
    public var hasNormals: Bool
    public var hasColors: Bool
    public var hasSizes: Bool
    public var hasTexcoords: Bool
    /// In order: they take the custom slots in this order, and become fields of the output.
    public var customAttributes: [PointsCustomAttribute]
    /// Each is an input port and `inputs.<name>`, read with `read(id)` and `count()`.
    public var streamInputs: [StreamKernelField]
    /// A stream input's name, to write as many points as it has, a GPU-written count included;
    /// empty for the Count input.
    public var countSource: String
    /// Metal source defining `pointsCompute`, which fills one point (see `PointsComputeNode`).
    public var kernelSource: String

    public init(hasNormals: Bool, hasColors: Bool, hasSizes: Bool, hasTexcoords: Bool,
                customAttributes: [PointsCustomAttribute], streamInputs: [StreamKernelField], countSource: String, kernelSource: String)
    {
        self.hasNormals = hasNormals
        self.hasColors = hasColors
        self.hasSizes = hasSizes
        self.hasTexcoords = hasTexcoords
        self.customAttributes = customAttributes
        self.streamInputs = streamInputs
        self.countSource = countSource
        self.kernelSource = kernelSource
    }

    /// Colored, sized points on a breathing sphere.
    public static let standard = PointsComputeSettings(hasNormals: false, hasColors: true, hasSizes: true, hasTexcoords: false,
                                                       customAttributes: [], streamInputs: [], countSource: "",
                                                       kernelSource: PointsComputeNode.defaultKernelSource)

    /// Custom attributes named as shader fields that don't clash with the standard ones, stream
    /// inputs a kernel can declare, and a count source among them.
    func normalized() -> PointsComputeSettings
    {
        var result = self
        result.customAttributes = PointsCustomAttribute.normalized(customAttributes, requiringIdentifiers: true)
            .filter { !Self.standardFieldNames.contains($0.name) }
        result.streamInputs = StreamKernelField.normalized(streamInputs, reserved: [], limit: StreamKernel.maximumInputs)
        if !result.streamInputs.contains(where: { $0.name == countSource }) { result.countSource = "" }
        return result
    }

    static let standardFieldNames: Set<String> = ["position", "normal", "color", "size", "texcoord"]
}
