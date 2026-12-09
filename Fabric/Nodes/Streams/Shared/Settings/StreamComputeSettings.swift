//
//  StreamComputeSettings.swift
//  Fabric
//

import Foundation
import Satin

/// The streams a Stream Compute node reads and writes, where its count comes from, and the function.
public struct StreamComputeSettings: NodeSettings
{
    /// Each is an input port and `inputs.<name>`, read with `read(id)` and `count()`.
    public var inputs: [StreamKernelField]
    /// Each is an output port and a field of `out`.
    public var outputs: [StreamKernelField]
    /// An input's name, to write as many elements as it has, a GPU-written count included; empty
    /// for the Count input.
    public var countSource: String
    /// Metal source defining `streamCompute`, which fills one element of every output.
    public var kernelSource: String

    public init(inputs: [StreamKernelField], outputs: [StreamKernelField], countSource: String, kernelSource: String)
    {
        self.inputs = inputs
        self.outputs = outputs
        self.countSource = countSource
        self.kernelSource = kernelSource
    }

    /// A spiral of positions, every frame.
    public static let standard = StreamComputeSettings(inputs: [],
                                                       outputs: [StreamKernelField(name: "position", elementType: .Vector3)],
                                                       countSource: "",
                                                       kernelSource: StreamComputeNode.defaultKernelSource)

    static let maximumOutputs = 8

    /// Inputs and outputs a kernel can declare, and a count source among the inputs.
    func normalized() -> StreamComputeSettings
    {
        var result = self
        result.inputs = StreamKernelField.normalized(inputs, reserved: [], limit: StreamKernel.maximumInputs)
        result.outputs = StreamKernelField.normalized(outputs, reserved: [], limit: Self.maximumOutputs)
        if !result.inputs.contains(where: { $0.name == countSource }) { result.countSource = "" }
        return result
    }
}
