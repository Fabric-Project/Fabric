//
//  StreamOperandRememberedValue.swift
//  Fabric
//

import Foundation
import simd

/// An operand value as the node saves it while its port is set aside.
struct StreamOperandRememberedValue: Codable
{
    var type: String
    var numbers: [Double]

    init?(_ value: PortValue)
    {
        switch value
        {
        case .Bool(let bool): type = PortType.Bool.rawValue; numbers = [bool ? 1 : 0]
        case .Int(let int): type = PortType.Int.rawValue; numbers = [Double(int)]
        case .Float(let float): type = PortType.Float.rawValue; numbers = [Double(float)]
        case .Vector2(let vector): type = PortType.Vector2.rawValue; numbers = [vector.x, vector.y].map(Double.init)
        case .Vector3(let vector): type = PortType.Vector3.rawValue; numbers = [vector.x, vector.y, vector.z].map(Double.init)
        case .Vector4(let vector): type = PortType.Vector4.rawValue; numbers = [vector.x, vector.y, vector.z, vector.w].map(Double.init)
        case .Transform(let matrix):
            type = PortType.Transform.rawValue
            numbers = [matrix.columns.0, matrix.columns.1, matrix.columns.2, matrix.columns.3].flatMap { [$0.x, $0.y, $0.z, $0.w] }.map(Double.init)
        default: return nil
        }
    }

    var portValue: PortValue?
    {
        let floats = numbers.map(Float.init)
        switch PortType(rawValue: type)
        {
        case .Bool where numbers.count == 1: return .Bool(numbers[0] != 0)
        case .Int where numbers.count == 1: return .Int(Int(numbers[0]))
        case .Float where numbers.count == 1: return .Float(floats[0])
        case .Vector2 where numbers.count == 2: return .Vector2(simd_float2(floats[0], floats[1]))
        case .Vector3 where numbers.count == 3: return .Vector3(simd_float3(floats[0], floats[1], floats[2]))
        case .Vector4 where numbers.count == 4: return .Vector4(simd_float4(floats[0], floats[1], floats[2], floats[3]))
        case .Transform where numbers.count == 16:
            return .Transform(simd_float4x4(simd_float4(floats[0 ..< 4]), simd_float4(floats[4 ..< 8]),
                                            simd_float4(floats[8 ..< 12]), simd_float4(floats[12 ..< 16])))
        default: return nil
        }
    }
}
