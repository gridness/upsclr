import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

/// Hardware-accelerated optical-flow frame generator powered by Apple VideoToolbox
/// `VTFrameRateConversionConfiguration` (macOS 15.4+, up to 8K 8192x4320).
@available(macOS 15.4, *)
final class VideoFrameInterpolator {
    let width: Int
    let height: Int

    private let processor: VTFrameProcessor
    private let srcPool: CVPixelBufferPool
    private let dstPool: CVPixelBufferPool
    private let ciContext: CIContext
    private var sessionActive = false

    init(width: Int, height: Int, ciContext: CIContext) throws {
        guard VTFrameRateConversionConfiguration.isSupported else {
            throw UpsclrError.videoError("VideoToolbox Frame Rate Conversion is not supported on this Mac.")
        }
        guard width <= 8192 && height <= 4320 else {
            throw UpsclrError.videoError("Frame generation supports outputs up to 8192×4320 (got \(width)×\(height)).")
        }
        guard let config = VTFrameRateConversionConfiguration(
            frameWidth: width,
            frameHeight: height,
            usePrecomputedFlow: false,
            qualityPrioritization: .quality,
            revision: .revision1
        ) else {
            throw UpsclrError.videoError("Could not initialize Frame Rate Conversion for \(width)×\(height).")
        }

        let proc = VTFrameProcessor()
        try proc.startSession(configuration: config)

        self.width = width
        self.height = height
        self.processor = proc
        self.ciContext = ciContext
        self.sessionActive = true
        self.srcPool = try PixelBufferTools.makePool(attributes: config.sourcePixelBufferAttributes)
        self.dstPool = try PixelBufferTools.makePool(attributes: config.destinationPixelBufferAttributes)
    }

    deinit {
        finish()
    }

    /// Converts an arbitrary pixel buffer into an IOSurface-backed `64RGBAHalf` frame suitable for FRC.
    func prepareFrame(from buffer: CVPixelBuffer, pts: CMTime) throws -> VTFrameProcessorFrame {
        let prepared: CVPixelBuffer
        if CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_64RGBAHalf
            && CVPixelBufferGetWidth(buffer) == width
            && CVPixelBufferGetHeight(buffer) == height
            && CVPixelBufferGetIOSurface(buffer) != nil
        {
            prepared = buffer
        } else {
            let dst = try PixelBufferTools.allocate(from: srcPool)
            PixelBufferTools.render(
                source: buffer,
                targetWidth: width,
                targetHeight: height,
                into: dst,
                ciContext: ciContext
            )
            prepared = dst
        }

        guard let frame = VTFrameProcessorFrame(buffer: prepared, presentationTimeStamp: pts) else {
            throw UpsclrError.videoError("Failed to create VTFrameProcessorFrame for frame interpolation.")
        }
        return frame
    }

    /// Generates intermediate frames between `sourceFrame` and `nextFrame` at each fractional phase in `(0, 1)`.
    func interpolate(
        from sourceFrame: VTFrameProcessorFrame,
        to nextFrame: VTFrameProcessorFrame,
        phases: [Float],
        outputPTS: [CMTime],
        isSequential: Bool,
        isolation: isolated (any Actor)? = #isolation
    ) async throws -> [CVPixelBuffer] {
        guard !phases.isEmpty, phases.count == outputPTS.count else {
            return []
        }

        var dstFrames: [VTFrameProcessorFrame] = []
        dstFrames.reserveCapacity(phases.count)
        var dstBuffers: [CVPixelBuffer] = []
        dstBuffers.reserveCapacity(phases.count)

        for pts in outputPTS {
            let buf = try PixelBufferTools.allocate(from: dstPool)
            guard let frame = VTFrameProcessorFrame(buffer: buf, presentationTimeStamp: pts) else {
                throw UpsclrError.videoError("Failed to allocate destination frame for interpolation.")
            }
            dstFrames.append(frame)
            dstBuffers.append(buf)
        }

        let submissionMode: VTFrameRateConversionParameters.SubmissionMode = isSequential ? .sequential : .random
        guard let params = VTFrameRateConversionParameters(
            sourceFrame: sourceFrame,
            nextFrame: nextFrame,
            opticalFlow: nil,
            interpolationPhase: phases,
            submissionMode: submissionMode,
            destinationFrames: dstFrames
        ) else {
            throw UpsclrError.videoError("Failed to build VTFrameRateConversionParameters.")
        }

        let proc = self.processor
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            proc.process(parameters: params) { _, error in
                if let error {
                    continuation.resume(throwing: UpsclrError.videoError(
                        "Frame generation failed: \(error.localizedDescription)"
                    ))
                } else {
                    continuation.resume()
                }
            }
        }

        for buf in dstBuffers {
            PixelBufferTools.propagateColorAttachments(from: sourceFrame.buffer, to: buf)
        }
        return dstBuffers
    }

    func finish() {
        if sessionActive {
            processor.endSession()
            sessionActive = false
        }
    }
}
