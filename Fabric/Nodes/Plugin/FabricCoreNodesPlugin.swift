//
//  FabricCoreNodesPlugin.swift
//  Fabric
//
//  Created by Anton Marini on 7/24/26.
//

import Foundation
import Satin
import simd

/// Embedded plugin that provides Fabric's built-in nodes.
///
/// This is intentionally loaded by `PluginLoader` before external bundles so
/// built-in nodes dogfood the same registry path as third-party nodes.
public final class FabricCoreNodesPlugin: NSObject, FabricPlugin
{
    public static let pluginID = "graphics.fabric.CoreNodes"

    public static func pluginDidLoad(bundle: Bundle) {}
    public static func pluginWillUnload() {}

    public static func additionalNodeClasses() -> [Node.Type]
    {
        graphNodeClasses
        + objectNodeClasses
        + geometryNodeClasses
        + pointsNodeClasses
        + streamsNodeClasses
        + materialNodeClasses
        + imageNodeClasses
        + parameterNodeClasses
        + debugNodeClasses
        + graphUtilityNodeClasses
    }

    public static func dynamicNodeWrappers() -> [NodeClassWrapper]
    {
        let bundle = Bundle.module
        var nodes: [NodeClassWrapper] = []

        for imageEffectType in Node.NodeType.ImageType.allCases
        {
            let singleChannelEffects = "Effects/\(imageEffectType.rawValue)"
            let twoChannelEffects = "EffectsTwoChannel/\(imageEffectType.rawValue)"
            let threeChannelEffects = "EffectsThreeChannel/\(imageEffectType.rawValue)"
            let computeSubdir = "Compute/\(imageEffectType.rawValue)"

            guard let singleChannelEffects = bundle.urls(forResourcesWithExtension: "metal", subdirectory: singleChannelEffects),
                  let twoChannelEffects = bundle.urls(forResourcesWithExtension: "metal", subdirectory: twoChannelEffects),
                  let threeChannelEffects = bundle.urls(forResourcesWithExtension: "metal", subdirectory: threeChannelEffects),
                  let singleChannelComputeEffects = bundle.urls(forResourcesWithExtension: "metal", subdirectory: computeSubdir)
            else
            {
                continue
            }

            for fileURL in singleChannelEffects + twoChannelEffects + threeChannelEffects
            {
                nodes.append(NodeClassWrapper(nodeClass: BaseImageNode.self,
                                              nodeType: .Image(imageType: imageEffectType),
                                              fileURL: fileURL,
                                              nodeName: fileURLToName(fileURL: fileURL),
                                              nodeDescription: shaderDescription(from: fileURL) ?? BaseImageNode.nodeDescription,
                                              pluginBundleID: pluginID))
            }

            for fileURL in singleChannelComputeEffects
            {
                nodes.append(NodeClassWrapper(nodeClass: BaseTextureComputeProcessorNode.self,
                                              nodeType: .Image(imageType: imageEffectType),
                                              fileURL: fileURL,
                                              nodeName: fileURLToName(fileURL: fileURL),
                                              nodeDescription: shaderDescription(from: fileURL) ?? BaseTextureComputeProcessorNode.nodeDescription,
                                              pluginBundleID: pluginID))
            }
        }

        return nodes.sorted { $0.nodeName < $1.nodeName }
    }

    private static func fileURLToName(fileURL: URL) -> String
    {
        let nodeName = fileURL.deletingPathExtension().lastPathComponent.replacing("ImageNode", with: "")
        return nodeName.titleCase
    }

    private static func shaderDescription(from fileURL: URL) -> String?
    {
        guard let data = try? Data(contentsOf: fileURL, options: .mappedIfSafe),
              let source = String(data: data, encoding: .utf8)
        else
        {
            return nil
        }

        for line in source.split(separator: "\n", maxSplits: 20, omittingEmptySubsequences: false)
        {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("// description:") else { continue }

            let description = trimmed.dropFirst("// description:".count).trimmingCharacters(in: .whitespaces)
            return description.isEmpty ? nil : description
        }

        return nil
    }

    // Each list holds one node type family, in `Node.NodeType.allCases`
    // order. Within a node type: the basic nodes, then compose and decompose,
    // then the advanced ones.

    private static let graphNodeClasses: [Node.Type] = [
        // Graph
        ClearNode.self,
        EnvironmentSkyboxNode.self,
        RenderInfoNode.self,
        IteratorInfoNode.self,

        // Sub Graph
        SubgraphNode.self,
        IteratorNode.self,
        EnvironmentNode.self,
        DeferredSubgraphNode.self,
    ]

    private static let objectNodeClasses: [Node.Type] = [
        // Mesh
        MeshNode.self,
        ImageMeshNode.self,
        ModelMeshNode.self,
        InstancedMeshNode.self,
        InstancedModelMeshNode.self,

        // Light
        DirectionalLightNode.self,
        PointLightNode.self,
        SpotLightNode.self,

        // Camera
        PerspectiveCameraNode.self,
        OrthographicCameraNode.self,
    ]

    private static let geometryNodeClasses: [Node.Type] = [
        // Compose
        GeometryComposeNode.self,
        GeometryDecomposeNode.self,
        SplatGeometryNode.self,
        
        // Basic Planar Geometry
        PlaneGeometryNode.self,
        RoundRectGeometryNode.self,
        TriangleGeometryNode.self,
        CircleGeometryNode.self,
        ArcGeometryNode.self,
        PerspectiveQuadGeometryNode.self,
        TesselatedTextGeometryNode.self,

        
        // Basic 3D Geo
        BoxGeometryNode.self,
        RoundBoxGeometryNode.self,
        ConeGeometryNode.self,
        CylinderGeometryNode.self,
        SphereGeometryNode.self,
        IcoSphereGeometryNode.self,
        PlatonicSolidGeometryNode.self,
        PrismGeometryNode.self,
        CapsuleGeometryNode.self,
        TubeGeometryNode.self,
        TorusGeometryNode.self,
        ExtrudedTextGeometryNode.self,
        
        // Non Standard
        CycloramaGeometryNode.self,
//        StrokeGeometryNode.self,
        SuperShapeGeometryNode.self,
        MobiusStripGeometryNode.self,
        HelicoidGeometryNode.self,
        SuperellipsoidGeometryNode.self,
        KleinBottleGeometryNode.self,
        CatenoidGeometryNode.self,
        ParaboloidGeometryNode.self,
        EnneperSurfaceGeometryNode.self,
        PseudosphereGeometryNode.self,
        DupinCyclideGeometryNode.self,
        RomanSurfaceGeometryNode.self,
        CrossCapGeometryNode.self,
        BourSurfaceGeometryNode.self,
        BreatherSurfaceGeometryNode.self,
        DiniSurfaceGeometryNode.self,

        //
        MathExpressionParametricGeometryNode.self,
        //PixelArrayToGeometryNode.self,
        PointsToLineGeometryNode.self,
        PointsToSweepGeometryNode.self,
//        GeometryToTransformArrayNode.self,

        // Pieces
        PieceInfoNode.self,
        TransformPiecesNode.self,
    ]

    private static let pointsNodeClasses: [Node.Type] = [
        
        ComposePointsNode.self,
        DecomposePointsNode.self,

        // Loader
        PointLoaderNode.self,
        GaussianSplatLoaderNode.self,

        // Points
        PointsCountNode.self,
        PointIndexNode.self,
        GetPointAttributeNode.self,
        SetPointAttributeNode.self,
        TransformPointsNode.self,
        PointsSortNode.self,
        PointsGatherNode.self,
        PointsSimplifyNode.self,

        PointsLineNode.self,
        PointsRingNode.self,
        PointsGridNode.self,
        PointsFromImageNode.self,
        PointsOnGeometryNode.self,
        PointsComputeNode.self,
    ]

    private static let streamsNodeClasses: [Node.Type] = [
        // Streams
        StreamCountNode.self,
        StreamIndexNode.self,
        RandomStreamNode.self,
        StreamNoiseNode.self,
        StreamRampNode.self,
        StreamMathNode.self,
        StreamFunctionNode.self,
        StreamBlendNode.self,
        StreamCompareNode.self,
        StreamLogicNode.self,
        StreamRangeNode.self,
        StreamRemapNode.self,
        StreamClampNode.self,
        StreamInterpolateNode.self,
        StreamTransformNode.self,

        ArrayToStreamNode.self,
        StreamToArrayNode.self,
        ImageToStreamNode.self,
        StreamToImageNode.self,
        StreamVectorComposeNode.self,
        StreamVectorDecomposeNode.self,
        StreamTransformComposeNode.self,
        StreamTransformDecomposeNode.self,
        StreamInterleaveNode.self,
        StreamDeinterleaveNode.self,
        StreamBroadcastNode.self,

        StreamSortNode.self,
        StreamGatherNode.self,
        StreamOffsetNode.self,
        StreamSplitNode.self,
        StreamSelectNode.self,
        StreamCompactNode.self,
        StreamEmitNode.self,
        StreamReduceNode.self,
        StreamScanNode.self,
        StreamBoundsNode.self,
        StreamPairwiseDistanceNode.self,
        StreamDistanceMatrixNode.self,
        StreamFeedbackNode.self,
        StreamAttractorNode.self,
        StreamVortexNode.self,
        InsideGeometryNode.self,
        StreamComputeNode.self,
    ]

    private static let materialNodeClasses: [Node.Type] = [
        // Material
        BasicColorMaterialNode.self,
        UVMaterialNode.self,
        BasicTextureMaterialNode.self,
        MatCapMaterialNode.self,
        BasicDiffuseMaterialNode.self,
        DepthMaterialNode.self,
        StandardMaterialNode.self,
        PBRMaterialNode.self,
        DisplacementMaterialNode.self,
        GaussianSplatMaterialNode.self,
    ]

    private static var imageNodeClasses: [Node.Type]
    {
        var classes: [Node.Type] = [
            // Image · Base Effect
            ImageResampleNode.self,
            LiveImageNode.self,

            // Image · Loader
            MovieProviderNode.self,
            CameraProviderNode.self,
            ImageProviderNode.self,
        ]
        #if os(macOS)
        classes.append(ScreenCaptureProviderNode.self)
        #endif
        #if FABRIC_SYPHON_ENABLED
        classes.append(contentsOf: [
            SyphonClientNode.self,
            SyphonServerNode.self,
        ])
        #endif
        classes.append(contentsOf: [
            // Image · Generator
            TestCardProviderNode.self,

            // Image · Color Adjust
            LUTProcessorNode.self,

            // Image · Mix
            BlendNode.self,

            // Image · Blur
            GaussianBlurNode.self,
            GaussianBlurChannelsNode.self,
            ZoomBlurNode.self,
            MotionBlurNode.self,
            PostProcessMotionBlurNode.self,
            DepthOfFieldNode.self,

            // Image · Distort
            KeypointDistortNode.self,

            // Image · Geometry
            TextureCropNode.self,
            MetalFXSpatialUpsample2xNode.self,

            // Image · Mask
            ForegroundMaskNode.self,
            PersonSegmentationMaskNode.self,

            // Image · Analysis
            ImageDimensions.self,
            PixelsToUnitsNode.self,
            UnitsoPixelsNode.self,
            ContourPathNode.self,
            LucasKanadeOpticalFlowNode.self,
            FacePoseAnalysisNode.self,
            HandPoseAnalysisNode.self,
        ])
        return classes
    }

    private static var parameterNodeClasses: [Node.Type]
    {
        var classes: [Node.Type] = [
            // Parameter · Time
            CurrentTimeNode.self,
            SystemTimeNode.self,
            TimestampNode.self,
            NumberSmoothNode.self,
            NumberLFONode.self,
            NumberPulseNode.self,
            TimelineNode.self,

            // Parameter · Router
            SignalNode.self,
            SwitchNode.self,
            GateNode.self,
            MatrixSwitchNode.self,
            SampleAndHoldNode.self,
            JavaScriptNode.self,

            // Parameter · Numeric
            ValueBlendNode.self,
            DistanceNode.self,
            EasingNode.self,
            TweenNode.self,
            RepeatNode.self,
            RippleRepeatNode.self,

            // Parameter · Boolean
            BooleanLogicNode.self,

            // Parameter · Number
            NumberUnaryOperator.self,
            NumberBinaryOperator.self,
            NumberLogicOperator.self,
            NumberRoundNode.self,
            NumberClampNode.self,
            NumberRemapNode.self,
            NumberIntegralNode.self,
            NumberGeneratorNode.self,
            NumberIndexGeneratorNode.self,
            NumberTriggerNode.self,
            GradientNoiseNode.self,
            MathExpressionNode.self,

            // Parameter · Vector
            ComposeVectorNode.self,
            DecomposeVectorNode.self,
            ComposeVectorArrayNode.self,
            DecomposeVectorArrayNode.self,

            // Parameter · Quaternion
            ComposeOrientationNode.self,
            DecomposeOrientationNode.self,
            ComposeOrientationArrayNode.self,
            DecomposeOrientationArrayNode.self,

            // Parameter · Transform
            TranslateTransformNode.self,
            RotateTransformNode.self,
            ScaleTransformNode.self,
            TransposeTransformNode.self,
            InvertTransformNode.self,

            ComposeTransformNode.self,
            DecomposeTransformNode.self,
            ComposeTransformArrayNode.self,
            DecomposeTransformArrayNode.self,

            TransformArrayMultiplyNode.self,

            // Parameter · Color
            MakeColorNode.self,

            // Parameter · String
            StringTrimNode.self,
            StringLengthNode.self,
            StringRangeNode.self,
            StringWrapNode.self,
            StringCaseNode.self,
            StringComparisonNode.self,
            StringJoinNode.self,
            StringSplitNode.self,
            StringDifferenceNode.self,
            StringFormatterNode.self,
            StringScannerNode.self,
            TimestampFormatterNode.self,
            TimecodeFormatterNode.self,

            DirectoryScannerNode.self,
            TextFileLoaderNode.self,
            LocalLLMNode.self,
            LocalVLMNode.self,

            // Parameter · Array
            ArrayCountNode.self,
            ArrayFirstValueNode.self,
            ArrayLastValueNode.self,
            ArrayIndexValueNode.self,
            ArrayAppendNode.self,
            ArrayReplaceValueAtIndexNode.self,
            ArraySplitAtIndexNode.self,
            ArraySubarrayNode.self,
            ArrayReverseNode.self,
            ArrayShuffleNode.self,
            ArrayQueueNode.self,

            PairwiseDistanceArrayNode.self,
            ArrayRangeInterpolateNode.self,
            ArrayResampleTypeAgnosticNode.self,

//            LinePointsNode.self,
//            RingPointsNode.self,
//            GridPointsNode.self,
//            PolyLineSimplifyNode.self,

            // Parameter · Dictionary
            DictionaryValueForKeyNode.self,
            DictionarySetValueForKeyNode.self,
            ComposeDictionaryNode.self,
            DecomposeDictionaryNode.self,
            DictionaryCountNode.self,
            DictionaryHasKeyNode.self,
            DictionaryRemoveKeyNode.self,
            DictionaryMergeNode.self,

            DictionaryFromJSONStringNode.self,

            // Parameter · IO
            CursorNode.self,
        ]
        #if os(macOS)
        classes.append(contentsOf: [
            KeyboardNode.self,
            HIDNode.self,
        ])
        #endif
        classes.append(contentsOf: [
            GameControllerNode.self,
            MIDIInputNode.self,
            OSCReceiveNode.self,
            DMXInputNode.self,
            DMXOutputNode.self,
            DMXFixtureNode.self,
            PixelMapNode.self,
            AudioSpectrumNode.self,
        ])
        return classes
    }

    private static let debugNodeClasses: [Node.Type] = [
        // Debug
        LogNode.self,
        VisualizeNode.self,
    ]

    private static let graphUtilityNodeClasses: [Node.Type] = [
        // Graph Utility. Made from a port's context menu and by auto-layout
        // (`PortType.parameterNodeClass`): every class it gives is registered,
        // so a graph holding one saves and opens.
        PassThroughNode<Bool>.self,
        PassThroughNode<Int>.self,
        PassThroughNode<Float>.self,
        PassThroughNode<String>.self,
        PassThroughNode<simd_float2>.self,
        PassThroughNode<simd_float3>.self,
        PassThroughNode<simd_float4>.self,
        ColorPassThroughNode.self,
        PassThroughNode<simd_quatf>.self,
        PassThroughNode<simd_float4x4>.self,
        PassThroughNode<Geometry>.self,
        PassThroughNode<Material>.self,
        PassThroughNode<FabricImage>.self,
        PassThroughNode<Satin.Points>.self,

        PassThroughNode<ContiguousArray<Bool>>.self,
        PassThroughNode<ContiguousArray<Int>>.self,
        PassThroughNode<ContiguousArray<Float>>.self,
        PassThroughNode<ContiguousArray<String>>.self,
        PassThroughNode<ContiguousArray<simd_float2>>.self,
        PassThroughNode<ContiguousArray<simd_float3>>.self,
        PassThroughNode<ContiguousArray<simd_float4>>.self,
        PassThroughNode<ContiguousArray<simd_quatf>>.self,
        PassThroughNode<ContiguousArray<simd_float4x4>>.self,
        PassThroughNode<ContiguousArray<Geometry>>.self,
        PassThroughNode<ContiguousArray<Material>>.self,
        PassThroughNode<ContiguousArray<FabricImage>>.self,
        PassThroughNode<ContiguousArray<Satin.Points>>.self,
        PassThroughNode<ContiguousArray<PortValue>>.self,

        PassThroughNode<Dictionary<String, PortValue>>.self,
        PassThroughNode<Dictionary<String, Bool>>.self,
        PassThroughNode<Dictionary<String, Int>>.self,
        PassThroughNode<Dictionary<String, Float>>.self,
        PassThroughNode<Dictionary<String, String>>.self,
        PassThroughNode<Dictionary<String, simd_float2>>.self,
        PassThroughNode<Dictionary<String, simd_float3>>.self,
        PassThroughNode<Dictionary<String, simd_float4>>.self,
        PassThroughNode<Dictionary<String, simd_quatf>>.self,
        PassThroughNode<Dictionary<String, simd_float4x4>>.self,
        PassThroughNode<Dictionary<String, Geometry>>.self,
        PassThroughNode<Dictionary<String, Material>>.self,
        PassThroughNode<Dictionary<String, FabricImage>>.self,
        PassThroughNode<Dictionary<String, Satin.Points>>.self,

        PassThroughNode<GPUStream<Bool>>.self,
        PassThroughNode<GPUStream<Int>>.self,
        PassThroughNode<GPUStream<Float>>.self,
        PassThroughNode<GPUStream<simd_float2>>.self,
        PassThroughNode<GPUStream<simd_float3>>.self,
        PassThroughNode<GPUStream<simd_float4>>.self,
        PassThroughNode<GPUStream<simd_float4x4>>.self,
    ]
}
