import AVFoundation
import CoreGraphics
import Foundation
import UniformTypeIdentifiers

public enum VideoEnginePreference: String, Codable, CaseIterable, Sendable {
    case auto
    case apple
    case coreml

    public var displayName: String {
        switch self {
        case .auto: return "Auto"
        case .apple: return "Apple Temporal SR"
        case .coreml: return "Core ML"
        }
    }

    public var summary: String {
        switch self {
        case .auto:
            return "Uses Apple Temporal SR for live-action video up to 1080p on macOS 26+, and Core ML for art, anime, >1080p, or macOS 15."
        case .apple:
            return "Apple VideoToolbox temporal super-resolution (macOS 26+, up to 1080p input, low flicker)."
        case .coreml:
            return "Runs Upsclr Core ML models per frame (macOS 15+, any resolution, supports Art/Anime/Photo and custom models)."
        }
    }
}

public enum VideoCodec: String, Codable, CaseIterable, Sendable {
    case hevc
    case h264
    case prores

    public var displayName: String {
        switch self {
        case .hevc: return "HEVC (H.265)"
        case .h264: return "H.264"
        case .prores: return "ProRes 422"
        }
    }

    public var fileExtension: String {
        switch self {
        case .hevc, .h264: return "mp4"
        case .prores: return "mov"
        }
    }

    public var avFileType: AVFileType {
        switch self {
        case .hevc, .h264: return .mp4
        case .prores: return .mov
        }
    }

    public var avCodecType: AVVideoCodecType {
        switch self {
        case .hevc: return .hevc
        case .h264: return .h264
        case .prores: return .proRes422
        }
    }

    public var utType: UTType {
        switch self {
        case .hevc, .h264: return .mpeg4Movie
        case .prores: return .quickTimeMovie
        }
    }

    public var supportsQualitySlider: Bool {
        switch self {
        case .hevc, .h264: return true
        case .prores: return false
        }
    }
}

public enum FrameRateTarget: Equatable, Hashable, Sendable {
    case source
    case multiplier(Double)
    case fixed(Double)

    public static let presets: [FrameRateTarget] = [
        .source,
        .multiplier(2),
        .multiplier(4),
        .fixed(60),
        .fixed(120),
    ]

    public init?(parsing raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.isEmpty || trimmed == "source" || trimmed == "off" || trimmed == "none" || trimmed == "1x" {
            self = .source
            return
        }
        if trimmed.hasSuffix("x") {
            let numStr = String(trimmed.dropLast())
            guard let factor = Double(numStr), factor >= 1.0, factor <= 8.0 else {
                return nil
            }
            if abs(factor - 1.0) < 0.01 {
                self = .source
            } else {
                self = .multiplier(factor)
            }
            return
        }
        let cleaned = trimmed.replacingOccurrences(of: "fps", with: "").trimmingCharacters(in: .whitespaces)
        guard let fps = Double(cleaned), fps >= 12.0, fps <= 240.0 else {
            return nil
        }
        self = .fixed(fps)
    }

    public var rawString: String {
        switch self {
        case .source:
            return "source"
        case .multiplier(let factor):
            if abs(factor.rounded() - factor) < 1e-4 {
                return "\(Int(factor.rounded()))x"
            }
            return String(format: "%.2gx", factor)
        case .fixed(let fps):
            if abs(fps.rounded() - fps) < 1e-4 {
                return "\(Int(fps.rounded()))"
            }
            return String(format: "%.2f", fps)
        }
    }

    public var displayName: String {
        switch self {
        case .source:
            return "Original (Off)"
        case .multiplier(let factor):
            if abs(factor.rounded() - factor) < 1e-4 {
                return "\(Int(factor.rounded()))× FPS"
            }
            return String(format: "%.2g× FPS", factor)
        case .fixed(let fps):
            if abs(fps.rounded() - fps) < 1e-4 {
                return "\(Int(fps.rounded())) fps"
            }
            return String(format: "%.2f fps", fps)
        }
    }

    public func resolvedTargetFPS(sourceFPS: Double) -> Double {
        let base = max(sourceFPS, 1.0)
        switch self {
        case .source:
            return base
        case .multiplier(let factor):
            return min(240.0, base * factor)
        case .fixed(let fps):
            return max(base, min(240.0, fps))
        }
    }

    public func requiresInterpolation(sourceFPS: Double) -> Bool {
        let target = resolvedTargetFPS(sourceFPS: sourceFPS)
        return target > sourceFPS * 1.02
    }
}

extension FrameRateTarget: Codable {
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let parsed = FrameRateTarget(parsing: raw) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid frame rate target: '\(raw)'"
            )
        }
        self = parsed
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawString)
    }
}

public enum AppleVideoSRModelState: String, Codable, Sendable {
    case unsupported
    case downloadRequired
    case downloading
    case ready

    public var displayName: String {
        switch self {
        case .unsupported: return "Requires macOS 26+"
        case .downloadRequired: return "Download Required"
        case .downloading: return "Downloading…"
        case .ready: return "Ready"
        }
    }
}

public struct VideoCapabilitiesStatus: Codable, Equatable, Sendable {
    public let frameRateConversionSupported: Bool
    public let appleSuperResolutionSupported: Bool
    public let appleSuperResolutionModelState: AppleVideoSRModelState
    public let appleSuperResolutionDownloadProgress: Double
    public let appleSuperResolutionMaxWidth: Int
    public let appleSuperResolutionMaxHeight: Int

    public init(
        frameRateConversionSupported: Bool,
        appleSuperResolutionSupported: Bool,
        appleSuperResolutionModelState: AppleVideoSRModelState,
        appleSuperResolutionDownloadProgress: Double,
        appleSuperResolutionMaxWidth: Int = 1920,
        appleSuperResolutionMaxHeight: Int = 1080
    ) {
        self.frameRateConversionSupported = frameRateConversionSupported
        self.appleSuperResolutionSupported = appleSuperResolutionSupported
        self.appleSuperResolutionModelState = appleSuperResolutionModelState
        self.appleSuperResolutionDownloadProgress = appleSuperResolutionDownloadProgress
        self.appleSuperResolutionMaxWidth = appleSuperResolutionMaxWidth
        self.appleSuperResolutionMaxHeight = appleSuperResolutionMaxHeight
    }
}

public struct VideoMetadata: @unchecked Sendable {
    public let url: URL
    public let width: Int
    public let height: Int
    public let nominalFPS: Double
    public let durationSeconds: Double
    public let estimatedFrameCount: Int
    public let hasAudio: Bool
    public let codecName: String
    public let isHDR: Bool
    public let colorSpaceLabel: String
    public let fileSizeBytes: Int64
    public let previewImage: CGImage?
    public let classification: ImageClassification

    public init(
        url: URL,
        width: Int,
        height: Int,
        nominalFPS: Double,
        durationSeconds: Double,
        estimatedFrameCount: Int,
        hasAudio: Bool,
        codecName: String,
        isHDR: Bool,
        colorSpaceLabel: String,
        fileSizeBytes: Int64,
        previewImage: CGImage?,
        classification: ImageClassification
    ) {
        self.url = url
        self.width = width
        self.height = height
        self.nominalFPS = nominalFPS
        self.durationSeconds = durationSeconds
        self.estimatedFrameCount = estimatedFrameCount
        self.hasAudio = hasAudio
        self.codecName = codecName
        self.isHDR = isHDR
        self.colorSpaceLabel = colorSpaceLabel
        self.fileSizeBytes = fileSizeBytes
        self.previewImage = previewImage
        self.classification = classification
    }
}

public struct VideoUpscaleOptions: Sendable {
    public var preset: UpscalePreset
    public var scale: Int
    public var modelID: String?
    public var targetSize: TargetSize
    public var engine: VideoEnginePreference
    public var frameRateTarget: FrameRateTarget
    public var codec: VideoCodec
    public var quality: Double
    public var preserveAudio: Bool
    public var allowAppleModelDownload: Bool
    public var tileSize: Int?
    public var tileOverlap: Int
    public var compute: ComputePreference

    public init(
        preset: UpscalePreset = .auto,
        scale: Int = 2,
        modelID: String? = nil,
        targetSize: TargetSize = TargetSize(),
        engine: VideoEnginePreference = .auto,
        frameRateTarget: FrameRateTarget = .source,
        codec: VideoCodec = .hevc,
        quality: Double = 0.90,
        preserveAudio: Bool = true,
        allowAppleModelDownload: Bool = true,
        tileSize: Int? = nil,
        tileOverlap: Int = 24,
        compute: ComputePreference = .all
    ) {
        self.preset = preset
        self.scale = scale
        self.modelID = modelID
        self.targetSize = targetSize
        self.engine = engine
        self.frameRateTarget = frameRateTarget
        self.codec = codec
        self.quality = quality
        self.preserveAudio = preserveAudio
        self.allowAppleModelDownload = allowAppleModelDownload
        self.tileSize = tileSize
        self.tileOverlap = tileOverlap
        self.compute = compute
    }

    public init(config: UpsclrConfig) {
        self.preset = config.preset
        self.scale = config.scale
        self.modelID = nil
        self.targetSize = TargetSize()
        self.engine = config.videoEngine
        self.frameRateTarget = config.videoFPS
        self.codec = config.videoCodec
        self.quality = config.quality
        self.preserveAudio = true
        self.allowAppleModelDownload = true
        self.tileSize = config.tileSize
        self.tileOverlap = config.tileOverlap
        self.compute = config.compute
    }
}

public struct VideoUpscaleProgress: Sendable {
    public let stage: String
    public let completedFrames: Int
    public let totalFrames: Int
    public let fraction: Double
    public let processingFPS: Double?
    public let etaSeconds: Double?

    public init(
        stage: String,
        completedFrames: Int,
        totalFrames: Int,
        fraction: Double,
        processingFPS: Double? = nil,
        etaSeconds: Double? = nil
    ) {
        self.stage = stage
        self.completedFrames = completedFrames
        self.totalFrames = totalFrames
        self.fraction = fraction
        self.processingFPS = processingFPS
        self.etaSeconds = etaSeconds
    }
}

public struct VideoUpscaleSummary: Codable, Sendable {
    public let inputPath: String
    public let outputPath: String
    public let engineUsed: String
    public let modelID: String
    public let modelName: String
    public let preset: String
    public let resolvedPreset: String
    public let classificationReason: String?
    public let inputWidth: Int
    public let inputHeight: Int
    public let outputWidth: Int
    public let outputHeight: Int
    public let inputFPS: Double
    public let outputFPS: Double
    public let frameGenUsed: Bool
    public let inputFrames: Int
    public let outputFrames: Int
    public let codec: String
    public let audioPreserved: Bool
    public let elapsedSeconds: Double
    public let outputBytes: Int64

    public init(
        inputPath: String,
        outputPath: String,
        engineUsed: String,
        modelID: String,
        modelName: String,
        preset: String,
        resolvedPreset: String,
        classificationReason: String?,
        inputWidth: Int,
        inputHeight: Int,
        outputWidth: Int,
        outputHeight: Int,
        inputFPS: Double,
        outputFPS: Double,
        frameGenUsed: Bool,
        inputFrames: Int,
        outputFrames: Int,
        codec: String,
        audioPreserved: Bool,
        elapsedSeconds: Double,
        outputBytes: Int64
    ) {
        self.inputPath = inputPath
        self.outputPath = outputPath
        self.engineUsed = engineUsed
        self.modelID = modelID
        self.modelName = modelName
        self.preset = preset
        self.resolvedPreset = resolvedPreset
        self.classificationReason = classificationReason
        self.inputWidth = inputWidth
        self.inputHeight = inputHeight
        self.outputWidth = outputWidth
        self.outputHeight = outputHeight
        self.inputFPS = inputFPS
        self.outputFPS = outputFPS
        self.frameGenUsed = frameGenUsed
        self.inputFrames = inputFrames
        self.outputFrames = outputFrames
        self.codec = codec
        self.audioPreserved = audioPreserved
        self.elapsedSeconds = elapsedSeconds
        self.outputBytes = outputBytes
    }
}
