import AVFoundation
import CoreGraphics
import CoreImage
import CoreMedia
import Foundation
import VideoToolbox

public enum VideoCapabilities {
    public static func status() -> VideoCapabilitiesStatus {
        let frcSupported: Bool = {
            if #available(macOS 15.4, *) {
                return VTFrameRateConversionConfiguration.isSupported
            }
            return false
        }()

        if #available(macOS 26.0, *) {
            let srSupported = VTSuperResolutionScalerConfiguration.isSupported
            if srSupported,
               let cfg = VTSuperResolutionScalerConfiguration(
                   frameWidth: 1920,
                   frameHeight: 1080,
                   scaleFactor: 4,
                   inputType: .video,
                   usePrecomputedFlow: false,
                   qualityPrioritization: .normal,
                   revision: .revision1
               )
            {
                let state: AppleVideoSRModelState
                switch cfg.configurationModelStatus {
                case .ready:
                    state = .ready
                case .downloading:
                    state = .downloading
                case .downloadRequired:
                    state = .downloadRequired
                @unknown default:
                    state = .downloadRequired
                }
                return VideoCapabilitiesStatus(
                    frameRateConversionSupported: frcSupported,
                    appleSuperResolutionSupported: true,
                    appleSuperResolutionModelState: state,
                    appleSuperResolutionDownloadProgress: Double(cfg.configurationModelPercentageAvailable)
                )
            }
            return VideoCapabilitiesStatus(
                frameRateConversionSupported: frcSupported,
                appleSuperResolutionSupported: false,
                appleSuperResolutionModelState: .unsupported,
                appleSuperResolutionDownloadProgress: 0
            )
        }

        return VideoCapabilitiesStatus(
            frameRateConversionSupported: frcSupported,
            appleSuperResolutionSupported: false,
            appleSuperResolutionModelState: .unsupported,
            appleSuperResolutionDownloadProgress: 0
        )
    }

    public static func downloadAppleSuperResolutionModel(
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws {
        guard #available(macOS 26.0, *) else {
            throw UpsclrError.videoError("Apple Temporal Super-Resolution requires macOS 26 or later.")
        }
        guard VTSuperResolutionScalerConfiguration.isSupported,
              let cfg = VTSuperResolutionScalerConfiguration(
                  frameWidth: 1920,
                  frameHeight: 1080,
                  scaleFactor: 4,
                  inputType: .video,
                  usePrecomputedFlow: false,
                  qualityPrioritization: .normal,
                  revision: .revision1
              )
        else {
            throw UpsclrError.videoError("Apple Temporal Super-Resolution is not supported on this Mac.")
        }

        if cfg.configurationModelStatus == .ready {
            onProgress?(1.0)
            return
        }

        let pollTask = Task {
            while !Task.isCancelled {
                onProgress?(Double(cfg.configurationModelPercentageAvailable))
                try? await Task.sleep(for: .milliseconds(250))
            }
        }
        defer { pollTask.cancel() }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            cfg.downloadConfigurationModel { error in
                if let error {
                    continuation.resume(throwing: UpsclrError.videoError(
                        "Failed to download Apple Super-Resolution model: \(error.localizedDescription)"
                    ))
                } else {
                    continuation.resume()
                }
            }
        }
        onProgress?(1.0)
    }
}

public enum VideoProbe {
    public static func inspect(url: URL) async throws -> VideoMetadata {
        let asset = AVURLAsset(url: url)
        let videoTracks = try await asset.loadTracks(withMediaType: .video)
        guard let videoTrack = videoTracks.first else {
            throw UpsclrError.videoError("No video track found in \(url.lastPathComponent).")
        }

        let naturalSize = try await videoTrack.load(.naturalSize)
        let preferredTransform = try await videoTrack.load(.preferredTransform)
        let transformedRect = CGRect(origin: .zero, size: naturalSize).applying(preferredTransform)
        let width = max(2, Int(abs(transformedRect.width).rounded()))
        let height = max(2, Int(abs(transformedRect.height).rounded()))

        let nominal = Double(try await videoTrack.load(.nominalFrameRate))
        let duration = try await asset.load(.duration)
        let durationSeconds = max(0, CMTimeGetSeconds(duration))
        let fps = nominal > 0.1 ? nominal : 30.0
        let estimatedFrames = max(1, Int((durationSeconds * fps).rounded()))

        let audioTracks = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
        let hasAudio = !audioTracks.isEmpty

        let formatDescs = (try? await videoTrack.load(.formatDescriptions)) ?? []
        let codecName: String = {
            guard let desc = formatDescs.first else { return "Video" }
            let subType = CMFormatDescriptionGetMediaSubType(desc)
            switch subType {
            case kCMVideoCodecType_HEVC: return "HEVC"
            case kCMVideoCodecType_H264: return "H.264"
            case kCMVideoCodecType_AppleProRes422: return "ProRes 422"
            case kCMVideoCodecType_AppleProRes422HQ: return "ProRes 422 HQ"
            case kCMVideoCodecType_AppleProRes422LT: return "ProRes 422 LT"
            case kCMVideoCodecType_AppleProRes4444: return "ProRes 4444"
            case kCMVideoCodecType_VP9: return "VP9"
            case kCMVideoCodecType_AV1: return "AV1"
            default:
                return fourCCString(subType)
            }
        }()

        let (isHDR, colorSpaceLabel) = inspectColorInfo(formatDescriptions: formatDescs)
        let fileSize = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value ?? 0

        let previewCG = try? await extractFrame(from: asset, atSeconds: min(durationSeconds * 0.1, 1.0))
        let classification: ImageClassification = {
            if let cg = previewCG {
                let loaded = ImageIOHelper.load(cgImage: cg, sourceURL: url)
                return ImageClassifier.classify(loaded)
            }
            return ImageClassification(recommendedPreset: .universal, reason: "Video content")
        }()

        return VideoMetadata(
            url: url,
            width: width,
            height: height,
            nominalFPS: fps,
            durationSeconds: durationSeconds,
            estimatedFrameCount: estimatedFrames,
            hasAudio: hasAudio,
            codecName: codecName,
            isHDR: isHDR,
            colorSpaceLabel: colorSpaceLabel,
            fileSizeBytes: fileSize,
            previewImage: previewCG,
            classification: classification
        )
    }

    public static func extractFrame(from asset: AVAsset, atSeconds seconds: Double) async throws -> CGImage {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.1, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.1, preferredTimescale: 600)
        let targetTime = CMTime(seconds: max(0, seconds), preferredTimescale: 600)
        let (cgImage, _) = try await generator.image(at: targetTime)
        return cgImage
    }

    public static func extractFrame(url: URL, atSeconds seconds: Double) async throws -> CGImage {
        let asset = AVURLAsset(url: url)
        return try await extractFrame(from: asset, atSeconds: seconds)
    }

    private static func inspectColorInfo(formatDescriptions: [CMFormatDescription]) -> (isHDR: Bool, label: String) {
        guard let desc = formatDescriptions.first,
              let extensions = CMFormatDescriptionGetExtensions(desc) as? [String: Any]
        else {
            return (false, "Rec. 709")
        }

        let transfer = extensions[kCVImageBufferTransferFunctionKey as String] as? String
        let primaries = extensions[kCVImageBufferColorPrimariesKey as String] as? String

        let isHDR = transfer == (kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String)
            || transfer == (kCVImageBufferTransferFunction_ITU_R_2100_HLG as String)

        if isHDR {
            if transfer == (kCVImageBufferTransferFunction_ITU_R_2100_HLG as String) {
                return (true, "Rec. 2020 HLG")
            }
            return (true, "Rec. 2020 PQ")
        }
        if primaries == (kCVImageBufferColorPrimaries_P3_D65 as String) {
            return (false, "Display P3")
        }
        if primaries == (kCVImageBufferColorPrimaries_ITU_R_2020 as String) {
            return (false, "Rec. 2020")
        }
        return (false, "Rec. 709")
    }

    private static func fourCCString(_ code: FourCharCode) -> String {
        let bytes: [UInt8] = [
            UInt8((code >> 24) & 0xFF),
            UInt8((code >> 16) & 0xFF),
            UInt8((code >> 8) & 0xFF),
            UInt8(code & 0xFF),
        ]
        return String(bytes: bytes, encoding: .ascii)?.trimmingCharacters(in: .whitespaces) ?? "Video"
    }
}
