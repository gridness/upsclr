import CoreGraphics
import CoreImage
import CoreMedia
import CoreML
import CoreVideo
import Foundation
import VideoToolbox

/// Sendable box for transferring non-Sendable CVPixelBuffer across async continuation boundaries
/// where exclusive ownership is guaranteed by the caller.
final class UnsafePixelBufferBox: @unchecked Sendable {
    let buffer: CVPixelBuffer
    init(_ buffer: CVPixelBuffer) {
        self.buffer = buffer
    }
}

enum PixelBufferTools {
    static func makeCIContext() -> CIContext {
        CIContext(options: [
            .cacheIntermediates: false,
            .priorityRequestLow: false,
        ])
    }

    static func makePool(attributes: [String: Any]) throws -> CVPixelBufferPool {
        var resolved = attributes
        if resolved[kCVPixelBufferIOSurfacePropertiesKey as String] == nil {
            resolved[kCVPixelBufferIOSurfacePropertiesKey as String] = [String: Any]()
        }
        var pool: CVPixelBufferPool?
        let status = CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, resolved as CFDictionary, &pool)
        guard status == kCVReturnSuccess, let pool else {
            throw UpsclrError.videoError("Failed to create CVPixelBufferPool (status \(status)).")
        }
        return pool
    }

    static func makePool(
        width: Int,
        height: Int,
        pixelFormat: OSType,
        ioSurface: Bool = true
    ) throws -> CVPixelBufferPool {
        var attrs: [String: Any] = [
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
            kCVPixelBufferPixelFormatTypeKey as String: pixelFormat,
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
        if ioSurface {
            attrs[kCVPixelBufferIOSurfacePropertiesKey as String] = [String: Any]()
        }
        return try makePool(attributes: attrs)
    }

    static func allocate(from pool: CVPixelBufferPool) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer)
        guard status == kCVReturnSuccess, let buffer else {
            throw UpsclrError.videoError("Failed to allocate CVPixelBuffer from pool (status \(status)).")
        }
        return buffer
    }

    static func propagateColorAttachments(from src: CVPixelBuffer, to dst: CVPixelBuffer) {
        CVBufferPropagateAttachments(src, dst)
    }

    static func render(
        source: CVPixelBuffer,
        preferredTransform: CGAffineTransform = .identity,
        targetWidth: Int,
        targetHeight: Int,
        into destination: CVPixelBuffer,
        ciContext: CIContext,
        colorSpace: CGColorSpace? = nil
    ) {
        var image = CIImage(cvPixelBuffer: source)

        if !preferredTransform.isIdentity {
            // CoreImage uses bottom-left origin while AVAsset track preferredTransform is top-left UI coords.
            // Applying the inverted-Y equivalent rotates/flips the frame upright cleanly.
            let w = image.extent.width
            let h = image.extent.height
            let flipToTopLeft = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: 0, ty: h)
            let oriented = flipToTopLeft.concatenating(preferredTransform)
            let rect = CGRect(x: 0, y: 0, width: w, height: h).applying(preferredTransform)
            let flipBack = CGAffineTransform(a: 1, b: 0, c: 0, d: -1, tx: -rect.origin.x, ty: rect.maxY)
            let ciTransform = oriented.concatenating(flipBack)
            image = image.transformed(by: ciTransform)
            if image.extent.origin != .zero {
                image = image.transformed(by: CGAffineTransform(translationX: -image.extent.origin.x, y: -image.extent.origin.y))
            }
        }

        let srcW = image.extent.width
        let srcH = image.extent.height
        let dstW = CGFloat(targetWidth)
        let dstH = CGFloat(targetHeight)

        if abs(srcW - dstW) > 0.5 || abs(srcH - dstH) > 0.5 {
            let scaleY = dstH / max(srcH, 1)
            let aspectRatio = (dstW / max(srcW, 1)) / max(scaleY, 1e-6)
            if let lanczos = CIFilter(name: "CILanczosScaleTransform") {
                lanczos.setValue(image, forKey: kCIInputImageKey)
                lanczos.setValue(scaleY, forKey: kCIInputScaleKey)
                lanczos.setValue(aspectRatio, forKey: kCIInputAspectRatioKey)
                if let scaled = lanczos.outputImage {
                    image = scaled
                } else {
                    image = image.transformed(by: CGAffineTransform(scaleX: dstW / max(srcW, 1), y: scaleY))
                }
            } else {
                image = image.transformed(by: CGAffineTransform(scaleX: dstW / max(srcW, 1), y: scaleY))
            }
        }

        let bounds = CGRect(x: 0, y: 0, width: dstW, height: dstH)
        let cs = colorSpace ?? inferredColorSpace(for: source)
        ciContext.render(image, to: destination, bounds: bounds, colorSpace: cs)
        propagateColorAttachments(from: source, to: destination)
    }

    static func inferredColorSpace(for buffer: CVPixelBuffer) -> CGColorSpace {
        if let rawCS = CVBufferCopyAttachment(buffer, kCVImageBufferCGColorSpaceKey, nil),
           CFGetTypeID(rawCS) == CGColorSpace.typeID
        {
            return (rawCS as! CGColorSpace)
        }
        let transfer = CVBufferCopyAttachment(buffer, kCVImageBufferTransferFunctionKey, nil) as? String
        let primaries = CVBufferCopyAttachment(buffer, kCVImageBufferColorPrimariesKey, nil) as? String
        if transfer == (kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String),
           let cs = CGColorSpace(name: CGColorSpace.itur_2100_PQ)
        {
            return cs
        }
        if transfer == (kCVImageBufferTransferFunction_ITU_R_2100_HLG as String),
           let cs = CGColorSpace(name: CGColorSpace.itur_2100_HLG)
        {
            return cs
        }
        if primaries == (kCVImageBufferColorPrimaries_P3_D65 as String),
           let cs = CGColorSpace(name: CGColorSpace.displayP3)
        {
            return cs
        }
        return CGColorSpace(name: CGColorSpace.itur_709) ?? CGColorSpace(name: CGColorSpace.sRGB)!
    }

    /// Computes a lightweight 32x18 luma thumbnail for fast scene-cut detection.
    static func lumaSignature(for buffer: CVPixelBuffer, ciContext: CIContext, scratchPool: CVPixelBufferPool) -> [UInt8]? {
        guard let small = try? allocate(from: scratchPool) else { return nil }
        let sw = CVPixelBufferGetWidth(small)
        let sh = CVPixelBufferGetHeight(small)
        let img = CIImage(cvPixelBuffer: buffer)
        let sx = CGFloat(sw) / max(img.extent.width, 1)
        let sy = CGFloat(sh) / max(img.extent.height, 1)
        let scaled = img.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
        ciContext.render(
            scaled,
            to: small,
            bounds: CGRect(x: 0, y: 0, width: sw, height: sh),
            colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!
        )

        CVPixelBufferLockBaseAddress(small, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(small, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(small) else { return nil }
        let rowBytes = CVPixelBufferGetBytesPerRow(small)
        let ptr = base.assumingMemoryBound(to: UInt8.self)

        var luma = [UInt8](repeating: 0, count: sw * sh)
        for y in 0..<sh {
            let row = ptr.advanced(by: y * rowBytes)
            let outRow = y * sw
            for x in 0..<sw {
                let p = x * 4
                let b = Int(row[p])
                let g = Int(row[p + 1])
                let r = Int(row[p + 2])
                luma[outRow + x] = UInt8((r * 77 + g * 150 + b * 29) >> 8)
            }
        }
        return luma
    }

    static func isSceneCut(previous: [UInt8]?, current: [UInt8]?, threshold: Double = 0.28) -> Bool {
        guard let prev = previous, let curr = current, prev.count == curr.count, !prev.isEmpty else {
            return false
        }
        var sumAbs = 0
        for i in 0..<prev.count {
            sumAbs += abs(Int(prev[i]) - Int(curr[i]))
        }
        let mad = Double(sumAbs) / (Double(prev.count) * 255.0)
        return mad >= threshold
    }

    /// Fast extraction of [0, 1] planar RGB from a 32BGRA pixel buffer.
    static func extractPlanarRGB(from bgraBuffer: CVPixelBuffer) throws -> [Float] {
        let width = CVPixelBufferGetWidth(bgraBuffer)
        let height = CVPixelBufferGetHeight(bgraBuffer)
        let count = width * height

        CVPixelBufferLockBaseAddress(bgraBuffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(bgraBuffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(bgraBuffer) else {
            throw UpsclrError.videoError("Could not access pixel buffer base address.")
        }

        let rowBytes = CVPixelBufferGetBytesPerRow(bgraBuffer)
        let srcPtr = base.assumingMemoryBound(to: UInt8.self)
        var rgb = [Float](repeating: 0, count: count * 3)
        let gOff = count
        let bOff = count * 2
        let inv255: Float = 1.0 / 255.0

        rgb.withUnsafeMutableBufferPointer { dstBuf in
            guard let dst = dstBuf.baseAddress else { return }
            for y in 0..<height {
                let row = srcPtr.advanced(by: y * rowBytes)
                let rowIdx = y * width
                for x in 0..<width {
                    let p = x * 4
                    let i = rowIdx + x
                    dst[i] = Float(row[p + 2]) * inv255
                    dst[gOff + i] = Float(row[p + 1]) * inv255
                    dst[bOff + i] = Float(row[p]) * inv255
                }
            }
        }
        return rgb
    }

    /// Fast write of [0, 1] planar RGB into a 32BGRA pixel buffer.
    static func writePlanarRGB(_ rgb: [Float], width: Int, height: Int, into bgraBuffer: CVPixelBuffer) throws {
        let count = width * height
        let gOff = count
        let bOff = count * 2

        CVPixelBufferLockBaseAddress(bgraBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(bgraBuffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(bgraBuffer) else {
            throw UpsclrError.videoError("Could not lock output pixel buffer.")
        }

        let rowBytes = CVPixelBufferGetBytesPerRow(bgraBuffer)
        let dstPtr = base.assumingMemoryBound(to: UInt8.self)

        rgb.withUnsafeBufferPointer { srcBuf in
            guard let src = srcBuf.baseAddress else { return }
            for y in 0..<height {
                let row = dstPtr.advanced(by: y * rowBytes)
                let rowIdx = y * width
                for x in 0..<width {
                    let p = x * 4
                    let i = rowIdx + x
                    let r = min(max(src[i], 0.0), 1.0)
                    let g = min(max(src[gOff + i], 0.0), 1.0)
                    let b = min(max(src[bOff + i], 0.0), 1.0)
                    row[p] = UInt8(b * 255.0 + 0.5)
                    row[p + 1] = UInt8(g * 255.0 + 0.5)
                    row[p + 2] = UInt8(r * 255.0 + 0.5)
                    row[p + 3] = 255
                }
            }
        }
    }
}

protocol VideoFrameUpscaler: AnyObject {
    var engineID: String { get }
    var modelID: String { get }
    var modelName: String { get }
    var outputWidth: Int { get }
    var outputHeight: Int { get }
    func upscaleFrame(
        _ sourceBuffer: CVPixelBuffer,
        pts: CMTime,
        isSceneCut: Bool,
        isolation: isolated (any Actor)?
    ) async throws -> CVPixelBuffer
    func finish()
}

extension VideoFrameUpscaler {
    func upscaleFrame(
        _ sourceBuffer: CVPixelBuffer,
        pts: CMTime,
        isSceneCut: Bool,
        isolation: isolated (any Actor)? = #isolation
    ) async throws -> CVPixelBuffer {
        try await upscaleFrame(sourceBuffer, pts: pts, isSceneCut: isSceneCut, isolation: isolation)
    }
}

/// No-op spatial upscaler used when scale == 1 (frame-generation-only mode).
final class PassthroughFrameUpscaler: VideoFrameUpscaler {
    let engineID = "passthrough"
    let modelID = "passthrough"
    let modelName = "Original Resolution (Frame Gen Only)"
    let outputWidth: Int
    let outputHeight: Int

    private let outputPool: CVPixelBufferPool
    private let ciContext: CIContext

    init(outputWidth: Int, outputHeight: Int, outputPixelFormat: OSType, ciContext: CIContext) throws {
        self.outputWidth = outputWidth
        self.outputHeight = outputHeight
        self.ciContext = ciContext
        self.outputPool = try PixelBufferTools.makePool(
            width: outputWidth,
            height: outputHeight,
            pixelFormat: outputPixelFormat,
            ioSurface: true
        )
    }

    func upscaleFrame(
        _ sourceBuffer: CVPixelBuffer,
        pts: CMTime,
        isSceneCut: Bool,
        isolation: isolated (any Actor)? = #isolation
    ) async throws -> CVPixelBuffer {
        let dst = try PixelBufferTools.allocate(from: outputPool)
        PixelBufferTools.render(
            source: sourceBuffer,
            targetWidth: outputWidth,
            targetHeight: outputHeight,
            into: dst,
            ciContext: ciContext
        )
        return dst
    }

    func finish() {}
}

/// Apple VideoToolbox temporal Super-Resolution scaler (macOS 26+, up to 1920x1080 video input, 4x native + Lanczos downscale for 2x/custom).
@available(macOS 26.0, *)
final class AppleTemporalSRUpscaler: VideoFrameUpscaler {
    let engineID = "apple-vt-sr"
    let modelID = "apple-vt-sr-4x"
    let modelName: String
    let outputWidth: Int
    let outputHeight: Int

    private let inputWidth: Int
    private let inputHeight: Int
    private let nativeOutWidth: Int
    private let nativeOutHeight: Int
    private let processor: VTFrameProcessor
    private let srcPool: CVPixelBufferPool
    private let srDstPool: CVPixelBufferPool
    private let resizedOutPool: CVPixelBufferPool?
    private let ciContext: CIContext

    private var previousSourceFrame: VTFrameProcessorFrame?
    private var previousOutputFrame: VTFrameProcessorFrame?
    private var sessionActive = false

    init(
        inputWidth: Int,
        inputHeight: Int,
        outputWidth: Int,
        outputHeight: Int,
        outputPixelFormat: OSType,
        ciContext: CIContext
    ) throws {
        guard VTSuperResolutionScalerConfiguration.isSupported else {
            throw UpsclrError.videoError("Apple Temporal Super-Resolution is not supported on this hardware.")
        }
        guard inputWidth <= 1920 && inputHeight <= 1080 else {
            throw UpsclrError.videoError(
                "Apple Temporal Super-Resolution supports video inputs up to 1920×1080 (got \(inputWidth)×\(inputHeight)). Use --video-engine coreml for larger videos."
            )
        }
        guard let config = VTSuperResolutionScalerConfiguration(
            frameWidth: inputWidth,
            frameHeight: inputHeight,
            scaleFactor: 4,
            inputType: .video,
            usePrecomputedFlow: false,
            qualityPrioritization: .normal,
            revision: .revision1
        ) else {
            throw UpsclrError.videoError("Could not configure Apple Temporal Super-Resolution for \(inputWidth)×\(inputHeight).")
        }
        guard config.configurationModelStatus == .ready else {
            throw UpsclrError.videoError("Apple Temporal Super-Resolution model has not been downloaded yet.")
        }

        let proc = VTFrameProcessor()
        try proc.startSession(configuration: config)

        self.inputWidth = inputWidth
        self.inputHeight = inputHeight
        self.nativeOutWidth = inputWidth * 4
        self.nativeOutHeight = inputHeight * 4
        self.outputWidth = outputWidth
        self.outputHeight = outputHeight
        self.processor = proc
        self.ciContext = ciContext
        self.sessionActive = true
        self.srcPool = try PixelBufferTools.makePool(attributes: config.sourcePixelBufferAttributes)
        self.srDstPool = try PixelBufferTools.makePool(attributes: config.destinationPixelBufferAttributes)

        let needsResizeOrConvert = (outputWidth != nativeOutWidth)
            || (outputHeight != nativeOutHeight)
            || (outputPixelFormat != kCVPixelFormatType_64RGBAHalf)
        if needsResizeOrConvert {
            self.resizedOutPool = try PixelBufferTools.makePool(
                width: outputWidth,
                height: outputHeight,
                pixelFormat: outputPixelFormat,
                ioSurface: true
            )
            self.modelName = (outputWidth == nativeOutWidth && outputHeight == nativeOutHeight)
                ? "Apple Temporal SR 4×"
                : "Apple Temporal SR 4× → \(outputWidth)×\(outputHeight)"
        } else {
            self.resizedOutPool = nil
            self.modelName = "Apple Temporal SR 4×"
        }
    }

    deinit {
        finish()
    }

    func upscaleFrame(
        _ sourceBuffer: CVPixelBuffer,
        pts: CMTime,
        isSceneCut: Bool,
        isolation: isolated (any Actor)? = #isolation
    ) async throws -> CVPixelBuffer {
        let srcBuf = try PixelBufferTools.allocate(from: srcPool)
        PixelBufferTools.render(
            source: sourceBuffer,
            targetWidth: inputWidth,
            targetHeight: inputHeight,
            into: srcBuf,
            ciContext: ciContext
        )

        let srDstBuf = try PixelBufferTools.allocate(from: srDstPool)
        guard let srcFrame = VTFrameProcessorFrame(buffer: srcBuf, presentationTimeStamp: pts),
              let dstFrame = VTFrameProcessorFrame(buffer: srDstBuf, presentationTimeStamp: pts)
        else {
            throw UpsclrError.videoError("Failed to wrap IOSurface pixel buffers for Apple Temporal SR.")
        }

        let usePrevious = !isSceneCut && previousSourceFrame != nil && previousOutputFrame != nil
        let submissionMode: VTSuperResolutionScalerParameters.SubmissionMode = usePrevious ? .sequential : .random
        guard let params = VTSuperResolutionScalerParameters(
            sourceFrame: srcFrame,
            previousFrame: usePrevious ? previousSourceFrame : nil,
            previousOutputFrame: usePrevious ? previousOutputFrame : nil,
            opticalFlow: nil,
            submissionMode: submissionMode,
            destinationFrame: dstFrame
        ) else {
            throw UpsclrError.videoError("Failed to build VTSuperResolutionScalerParameters.")
        }

        let proc = self.processor
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            proc.process(parameters: params) { _, error in
                if let error {
                    continuation.resume(throwing: UpsclrError.videoError("Apple Temporal SR failed: \(error.localizedDescription)"))
                } else {
                    continuation.resume()
                }
            }
        }

        PixelBufferTools.propagateColorAttachments(from: srcBuf, to: srDstBuf)
        previousSourceFrame = srcFrame
        previousOutputFrame = dstFrame

        if let resizedOutPool {
            let finalDst = try PixelBufferTools.allocate(from: resizedOutPool)
            PixelBufferTools.render(
                source: srDstBuf,
                targetWidth: outputWidth,
                targetHeight: outputHeight,
                into: finalDst,
                ciContext: ciContext
            )
            return finalDst
        }

        return srDstBuf
    }

    func finish() {
        if sessionActive {
            processor.endSession()
            sessionActive = false
        }
        previousSourceFrame = nil
        previousOutputFrame = nil
    }
}

/// Per-frame Core ML video upscaler using Upsclr's bundled or custom models (works on macOS 15+, any resolution, Art/Photo/Universal).
final class CoreMLVideoFrameUpscaler: VideoFrameUpscaler {
    let engineID = "coreml"
    let modelID: String
    let modelName: String
    let outputWidth: Int
    let outputHeight: Int

    private let descriptor: ModelDescriptor
    private let mlModel: MLModel
    private let inputWidth: Int
    private let inputHeight: Int
    private let tileSize: Int
    private let tileOverlap: Int
    private let ciContext: CIContext
    private let bgraInputPool: CVPixelBufferPool
    private let bgraNativeOutPool: CVPixelBufferPool
    private let finalOutPool: CVPixelBufferPool?

    init(
        descriptor: ModelDescriptor,
        mlModel: MLModel,
        inputWidth: Int,
        inputHeight: Int,
        outputWidth: Int,
        outputHeight: Int,
        outputPixelFormat: OSType,
        tileSize: Int,
        tileOverlap: Int,
        ciContext: CIContext
    ) throws {
        self.descriptor = descriptor
        self.mlModel = mlModel
        self.modelID = descriptor.id
        let nativeW = inputWidth * descriptor.scale
        let nativeH = inputHeight * descriptor.scale
        self.modelName = (outputWidth == nativeW && outputHeight == nativeH)
            ? descriptor.displayName
            : "\(descriptor.displayName) → \(outputWidth)×\(outputHeight)"
        self.inputWidth = inputWidth
        self.inputHeight = inputHeight
        self.outputWidth = outputWidth
        self.outputHeight = outputHeight
        self.tileSize = tileSize
        self.tileOverlap = tileOverlap
        self.ciContext = ciContext

        self.bgraInputPool = try PixelBufferTools.makePool(
            width: inputWidth,
            height: inputHeight,
            pixelFormat: kCVPixelFormatType_32BGRA,
            ioSurface: true
        )
        self.bgraNativeOutPool = try PixelBufferTools.makePool(
            width: nativeW,
            height: nativeH,
            pixelFormat: kCVPixelFormatType_32BGRA,
            ioSurface: true
        )

        if outputWidth != nativeW || outputHeight != nativeH || outputPixelFormat != kCVPixelFormatType_32BGRA {
            self.finalOutPool = try PixelBufferTools.makePool(
                width: outputWidth,
                height: outputHeight,
                pixelFormat: outputPixelFormat,
                ioSurface: true
            )
        } else {
            self.finalOutPool = nil
        }
    }

    func upscaleFrame(
        _ sourceBuffer: CVPixelBuffer,
        pts: CMTime,
        isSceneCut: Bool,
        isolation: isolated (any Actor)? = #isolation
    ) async throws -> CVPixelBuffer {
        try Task.checkCancellation()

        // Ensure 32BGRA input buffer at exact inputWidth x inputHeight
        let inputBGRA: CVPixelBuffer
        if CVPixelBufferGetPixelFormatType(sourceBuffer) == kCVPixelFormatType_32BGRA
            && CVPixelBufferGetWidth(sourceBuffer) == inputWidth
            && CVPixelBufferGetHeight(sourceBuffer) == inputHeight
        {
            inputBGRA = sourceBuffer
        } else {
            let converted = try PixelBufferTools.allocate(from: bgraInputPool)
            PixelBufferTools.render(
                source: sourceBuffer,
                targetWidth: inputWidth,
                targetHeight: inputHeight,
                into: converted,
                ciContext: ciContext
            )
            inputBGRA = converted
        }

        let inputRGB = try PixelBufferTools.extractPlanarRGB(from: inputBGRA)
        let processed = try TileProcessor.upscalePlanarRGB(
            inputRGB: inputRGB,
            width: inputWidth,
            height: inputHeight,
            model: mlModel,
            scale: descriptor.scale,
            tileSize: tileSize,
            overlap: tileOverlap,
            onTileComplete: nil
        )

        let nativeOut = try PixelBufferTools.allocate(from: bgraNativeOutPool)
        try PixelBufferTools.writePlanarRGB(
            processed.rgb,
            width: processed.outWidth,
            height: processed.outHeight,
            into: nativeOut
        )
        PixelBufferTools.propagateColorAttachments(from: sourceBuffer, to: nativeOut)

        if let finalOutPool {
            let finalDst = try PixelBufferTools.allocate(from: finalOutPool)
            PixelBufferTools.render(
                source: nativeOut,
                targetWidth: outputWidth,
                targetHeight: outputHeight,
                into: finalDst,
                ciContext: ciContext
            )
            return finalDst
        }

        return nativeOut
    }

    func finish() {}
}
