//
//  GraphMovieExporter.swift
//  Fabric Editor
//
//  Created by Codex on 4/8/26.
//

import Foundation
import AVFoundation
import CoreVideo
import Metal
import simd
import VideoToolbox
import Fabric
import Satin

enum GraphMovieExportCodec : String, CaseIterable, Identifiable {
    var id: String { self.rawValue }
    
    case h264
    case hevc
    case proRes422
    case proRes4444

    var label: String {
        switch self {
        case .h264:
            return "H.264"
        case .hevc:
            return "HEVC"
        case .proRes422:
            return "ProRes 422"
        case .proRes4444:
            return "ProRes 4444"
        }
    }

    var avCodec: AVVideoCodecType {
        switch self {
        case .h264:
            return .h264
        case .hevc:
            return .hevc
        case .proRes422:
            return .proRes422
        case .proRes4444:
            return .proRes4444
        }
    }

    var supportedColorOutputs: [GraphMovieExportColorOutput] {
        switch self {
        case .h264:
            return [.rec709, .displayP3]
        case .hevc, .proRes422, .proRes4444:
            return GraphMovieExportColorOutput.allCases
        }
    }

    var supportsTransparency: Bool {
        self == .proRes4444
    }
}

/// How the conversion shader encodes a frame. Raw values match GraphMovieExportColorConversion.metal.
enum GraphMovieExportTransfer: UInt32 {
    case sRGB = 0
    case perceptualQuantizer = 1
    case hybridLogGamma = 2
}

/// The color space a movie is written in.
///
/// A graph's colors are extended linear sRGB: a float16 `CAMetalLayer`, like the output view's, takes
/// that color space when its pixel format is set.
enum GraphMovieExportColorOutput: String, CaseIterable, Identifiable {
    var id: String { self.rawValue }

    case rec709
    case displayP3
    case hdrPQ
    case hdrHLG

    var label: String {
        switch self {
        case .rec709:
            return "SDR (Rec. 709)"
        case .displayP3:
            return "SDR Wide Color (Display P3)"
        case .hdrPQ:
            return "HDR (Rec. 2020 PQ)"
        case .hdrHLG:
            return "HDR (Rec. 2020 HLG)"
        }
    }

    var transfer: GraphMovieExportTransfer {
        switch self {
        case .rec709, .displayP3:
            return .sRGB
        case .hdrPQ:
            return .perceptualQuantizer
        case .hdrHLG:
            return .hybridLogGamma
        }
    }

    /// Converts linear sRGB to this output's linear primaries. Every output has sRGB's D65 white point.
    var linearSRGBToMoviePrimaries: simd_float3x3 {
        switch self {
        case .rec709:
            return matrix_identity_float3x3
        case .displayP3:
            return simd_float3x3(rows: [
                SIMD3(0.822462, 0.177538, 0),
                SIMD3(0.033194, 0.966806, 0),
                SIMD3(0.017083, 0.072397, 0.910520),
            ])
        case .hdrPQ, .hdrHLG:
            return simd_float3x3(rows: [
                SIMD3(0.627404, 0.329283, 0.043313),
                SIMD3(0.069097, 0.919541, 0.011362),
                SIMD3(0.016391, 0.088013, 0.895596),
            ])
        }
    }

    /// Wide color and HDR band visibly at 8 bits.
    var requiresTenBitEncoding: Bool {
        self != .rec709
    }

    /// The tags for the movie file, under the `AVVideoColorPropertiesKey` keys.
    var videoColorProperties: [String: String] {
        switch self {
        case .rec709:
            return [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_IEC_sRGB,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ]
        case .displayP3:
            return [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_P3_D65,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_IEC_sRGB,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ]
        case .hdrPQ:
            return [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_SMPTE_ST_2084_PQ,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020,
            ]
        case .hdrHLG:
            return [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_2100_HLG,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020,
            ]
        }
    }

    /// The tags for each frame. They must match the file's, or the writer converts the frames.
    var pixelBufferAttachments: [String: String] {
        let attachmentKeys = [
            AVVideoColorPrimariesKey: kCVImageBufferColorPrimariesKey as String,
            AVVideoTransferFunctionKey: kCVImageBufferTransferFunctionKey as String,
            AVVideoYCbCrMatrixKey: kCVImageBufferYCbCrMatrixKey as String,
        ]

        return self.videoColorProperties.reduce(into: [:]) { attachments, property in
            if let attachmentKey = attachmentKeys[property.key] {
                attachments[attachmentKey] = property.value
            }
        }
    }
}

/// Matches the struct of the same name in GraphMovieExportColorConversion.metal.
private struct GraphMovieExportColorConversionUniforms {
    let linearSRGBToMoviePrimaries: simd_float3x3
    let transfer: UInt32
    let preservesAlpha: UInt32
    /// Where a graph's 1.0 lands in HDR: ITU-R BT.2408 diffuse white.
    let referenceWhiteNits: Float = 203
    let hybridLogGammaPeakNits: Float = 1000
}

struct GraphMovieExportConfiguration {
    let url: URL
    let size: (width: Int, height: Int)
    let startTime: TimeInterval
    let duration: TimeInterval
    let frameRate: Double
    let codec: GraphMovieExportCodec
    let colorOutput: GraphMovieExportColorOutput
    /// Keeps the graph's alpha, for codecs that store it. Otherwise frames are opaque, as the output view shows them.
    let includesTransparency: Bool

    var expectedFrameCount: Int? {
        guard self.frameRate > 0 else {
            return nil
        }

        guard self.duration > 0 else {
            return nil
        }

        let frameCount = Int((self.duration * self.frameRate).rounded(.down))
        guard frameCount > 0 else {
            return nil
        }

        return frameCount
    }
}

enum GraphMovieExporterError: Error {
    case invalidFrameRate
    case invalidDuration
    case invalidFrameCount
    case writerInputAppendFailed
    case missingPixelBufferPool
    case pixelBufferCreationFailed
    case textureCacheCreationFailed
    case textureCreationFailed
    case colorConversionFailed(Error?)
    case unsupportedColorOutput
    case writerInputNotReady
    case assetWriterFailed(Error?)
}

final class GraphMovieExporter {
    private let graph: Graph
    private let context: Context
    private let configuration: GraphMovieExportConfiguration

    init(graph: Graph, context: Context, configuration: GraphMovieExportConfiguration) {
        self.graph = graph
        self.context = context
        self.configuration = configuration
    }

    func export(
        progressHandler: (@MainActor @Sendable (_ completedFrames: Int, _ totalFrames: Int) -> Void)? = nil
    ) async throws {
        guard self.configuration.frameRate > 0 else {
            throw GraphMovieExporterError.invalidFrameRate
        }

        guard self.configuration.duration > 0 else {
            throw GraphMovieExporterError.invalidDuration
        }

        guard let frameCount = self.configuration.expectedFrameCount else {
            throw GraphMovieExporterError.invalidFrameCount
        }

        guard self.configuration.codec.supportedColorOutputs.contains(self.configuration.colorOutput) else {
            throw GraphMovieExporterError.unsupportedColorOutput
        }

        let colorConversionPipeline = try self.makeColorConversionPipeline()
        guard let commandQueue = self.context.device.makeCommandQueue() else {
            throw GraphMovieExporterError.colorConversionFailed(nil)
        }

        let writer = try AVAssetWriter(outputURL: self.configuration.url, fileType: .mov)
        let writerInput = AVAssetWriterInput(mediaType: .video, outputSettings: self.videoSettings())
        writerInput.expectsMediaDataInRealTime = false

        let sourcePixelBufferAttributes: [String: Any] = [
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_64RGBAHalf),
            kCVPixelBufferWidthKey as String: self.configuration.size.width,
            kCVPixelBufferHeightKey as String: self.configuration.size.height,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
        ]

        let adaptor = AVAssetWriterInputPixelBufferAdaptor(
            assetWriterInput: writerInput,
            sourcePixelBufferAttributes: sourcePixelBufferAttributes
        )

        guard writer.canAdd(writerInput) else {
            throw GraphMovieExporterError.assetWriterFailed(writer.error)
        }

        writer.add(writerInput)

        guard writer.startWriting() else {
            throw GraphMovieExporterError.assetWriterFailed(writer.error)
        }

        writer.startSession(atSourceTime: .zero)

        var textureCache: CVMetalTextureCache?
        let textureAttributes = [kCVMetalTextureUsage: MTLTextureUsage.shaderWrite.rawValue] as CFDictionary
        let cacheStatus = CVMetalTextureCacheCreate(
            kCFAllocatorDefault,
            nil,
            self.context.device,
            textureAttributes,
            &textureCache
        )

        guard cacheStatus == kCVReturnSuccess, let textureCache else {
            throw GraphMovieExporterError.textureCacheCreationFailed
        }

        guard let pixelBufferPool = adaptor.pixelBufferPool else {
            throw GraphMovieExporterError.missingPixelBufferPool
        }

        let renderer = GraphExportRenderer(
            graph: try self.makeExportGraphCopy(),
            context: self.context,
            size: self.configuration.size
        )

        let colorTexture = try self.makeIntermediateColorTexture()
        let depthTexture = try self.makeIntermediateDepthTexture()

        try renderer.start()

        let frameDuration = self.frameDuration()

        do {
            for frameIndex in 0 ..< frameCount {
                try Task.checkCancellation()

                var pixelBuffer: CVPixelBuffer?
                let pixelBufferStatus = CVPixelBufferPoolCreatePixelBuffer(
                    kCFAllocatorDefault,
                    pixelBufferPool,
                    &pixelBuffer
                )

                guard pixelBufferStatus == kCVReturnSuccess, let pixelBuffer else {
                    throw GraphMovieExporterError.pixelBufferCreationFailed
                }

                var cvMetalTexture: CVMetalTexture?
                let textureStatus = CVMetalTextureCacheCreateTextureFromImage(
                    kCFAllocatorDefault,
                    textureCache,
                    pixelBuffer,
                    nil,
                    .rgba16Float,
                    self.configuration.size.width,
                    self.configuration.size.height,
                    0,
                    &cvMetalTexture
                )

                guard textureStatus == kCVReturnSuccess,
                      let cvMetalTexture,
                      let movieFrameTexture = CVMetalTextureGetTexture(cvMetalTexture) else {
                    throw GraphMovieExporterError.textureCreationFailed
                }

                let graphTime = self.configuration.startTime + (Double(frameIndex) / self.configuration.frameRate)
                try renderer.renderFrame(
                    into: colorTexture,
                    depthTexture: depthTexture,
                    time: graphTime
                )

                try self.convertColor(
                    from: colorTexture,
                    to: movieFrameTexture,
                    pipeline: colorConversionPipeline,
                    commandQueue: commandQueue
                )

                CVBufferSetAttachments(
                    pixelBuffer,
                    self.configuration.colorOutput.pixelBufferAttachments as CFDictionary,
                    .shouldPropagate
                )

                let presentationTime = CMTimeMultiply(frameDuration, multiplier: Int32(frameIndex))
                try await self.waitUntilReadyForMoreMediaData(writer: writer, writerInput: writerInput)
                guard adaptor.append(pixelBuffer, withPresentationTime: presentationTime) else {
                    throw GraphMovieExporterError.writerInputAppendFailed
                }

                await progressHandler?(frameIndex + 1, frameCount)
            }
        } catch {
            try? renderer.finish()
            writerInput.markAsFinished()
            writer.cancelWriting()
            throw error
        }

        try renderer.finish()
        writerInput.markAsFinished()

        if let completionError = try await self.finishWriting(writer) {
            throw GraphMovieExporterError.assetWriterFailed(completionError)
        }
    }

    private func videoSettings() -> [String: Any] {
        var settings: [String: Any] = [
            AVVideoCodecKey: self.configuration.codec.avCodec,
            AVVideoWidthKey: self.configuration.size.width,
            AVVideoHeightKey: self.configuration.size.height,
            AVVideoColorPropertiesKey: self.configuration.colorOutput.videoColorProperties,
        ]

        if self.configuration.codec == .hevc, self.configuration.colorOutput.requiresTenBitEncoding {
            settings[AVVideoCompressionPropertiesKey] = [
                AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main10_AutoLevel as String,
            ]
        }

        return settings
    }

    private func makeColorConversionPipeline() throws -> MTLComputePipelineState {
        guard let function = self.context.device.makeDefaultLibrary()?
            .makeFunction(name: "convertGraphMovieExportColor") else {
            throw GraphMovieExporterError.colorConversionFailed(nil)
        }

        return try self.context.device.makeComputePipelineState(function: function)
    }

    /// Writes the rendered frame to the movie frame in the movie's color space, and waits for it.
    private func convertColor(
        from renderedFrame: MTLTexture,
        to movieFrame: MTLTexture,
        pipeline: MTLComputePipelineState,
        commandQueue: MTLCommandQueue
    ) throws {
        guard let commandBuffer = commandQueue.makeCommandBuffer(),
              let encoder = commandBuffer.makeComputeCommandEncoder() else {
            throw GraphMovieExporterError.colorConversionFailed(nil)
        }

        let preservesAlpha = self.configuration.includesTransparency && self.configuration.codec.supportsTransparency
        var uniforms = GraphMovieExportColorConversionUniforms(
            linearSRGBToMoviePrimaries: self.configuration.colorOutput.linearSRGBToMoviePrimaries,
            transfer: self.configuration.colorOutput.transfer.rawValue,
            preservesAlpha: preservesAlpha ? 1 : 0
        )

        encoder.label = "Movie Export Color Conversion"
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(renderedFrame, index: 0)
        encoder.setTexture(movieFrame, index: 1)
        encoder.setBytes(&uniforms, length: MemoryLayout<GraphMovieExportColorConversionUniforms>.stride, index: 0)
        encoder.dispatchThreads(
            MTLSize(width: movieFrame.width, height: movieFrame.height, depth: 1),
            threadsPerThreadgroup: MTLSize(
                width: pipeline.threadExecutionWidth,
                height: pipeline.maxTotalThreadsPerThreadgroup / pipeline.threadExecutionWidth,
                depth: 1
            )
        )
        encoder.endEncoding()

        commandBuffer.commit()
        commandBuffer.waitUntilCompleted()

        if commandBuffer.status == .error {
            throw GraphMovieExporterError.colorConversionFailed(commandBuffer.error)
        }
    }

    private func makeExportGraphCopy() throws -> Graph {
        let encoder = JSONEncoder()
        let graphData = try encoder.encode(self.graph)

        let decoder = JSONDecoder()
        decoder.context = DecoderContext(
            documentContext: self.context,
            fileReferenceBaseURL: self.graph.fileReferenceBaseURL
        )
        return try decoder.decode(Graph.self, from: graphData)
    }

    private func frameDuration() -> CMTime {
        switch self.configuration.frameRate {
        case 23.976:
            return CMTime(value: 1001, timescale: 24000)
        case 29.97:
            return CMTime(value: 1001, timescale: 30000)
        case 59.94:
            return CMTime(value: 1001, timescale: 60000)
        default:
            let preferredTimescale: CMTimeScale = 600_000
            let secondsPerFrame = 1.0 / self.configuration.frameRate
            let frameValue = Int64((secondsPerFrame * Double(preferredTimescale)).rounded())
            return CMTime(value: frameValue, timescale: preferredTimescale)
        }
    }

    private func makeIntermediateColorTexture() throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: self.context.colorPixelFormat,
            width: self.configuration.size.width,
            height: self.configuration.size.height,
            mipmapped: false
        )
        descriptor.usage = [.renderTarget, .shaderRead]

        guard let texture = self.context.device.makeTexture(descriptor: descriptor) else {
            throw GraphMovieExporterError.textureCreationFailed
        }

        return texture
    }

    private func makeIntermediateDepthTexture() throws -> MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: self.context.depthPixelFormat,
            width: self.configuration.size.width,
            height: self.configuration.size.height,
            mipmapped: false
        )
        descriptor.storageMode = .private
        descriptor.usage = [.renderTarget]

        guard let texture = self.context.device.makeTexture(descriptor: descriptor) else {
            throw GraphMovieExporterError.textureCreationFailed
        }

        return texture
    }

    private func finishWriting(_ writer: AVAssetWriter) async throws -> Error? {
        try await withCheckedThrowingContinuation { continuation in
            writer.finishWriting {
                continuation.resume(returning: writer.error)
            }
        }
    }

    private func waitUntilReadyForMoreMediaData(
        writer: AVAssetWriter,
        writerInput: AVAssetWriterInput
    ) async throws {
        while !writerInput.isReadyForMoreMediaData {
            try Task.checkCancellation()

            if writer.status == .failed || writer.status == .cancelled {
                throw GraphMovieExporterError.assetWriterFailed(writer.error)
            }

            try await Task.sleep(for: .milliseconds(1))
        }
    }
}
