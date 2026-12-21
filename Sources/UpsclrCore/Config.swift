import Foundation

public enum ConfigKey: String, CaseIterable, Sendable {
    case preset
    case scale
    case format
    case quality
    case tileSize = "tile-size"
    case tileOverlap = "tile-overlap"
    case compute
    case suffix
    case preserveMetadata = "preserve-metadata"
    case customModelsDir = "custom-models-dir"
    case videoEngine = "video-engine"
    case videoCodec = "video-codec"
    case videoFPS = "video-fps"
    case quickAction = "quick-action"

    public var description: String {
        switch self {
        case .preset: return "Default upscaling preset (auto, universal, photo, art)"
        case .scale: return "Default scale factor (2 or 4)"
        case .format: return "Default image output format (same, png, jpeg, heic, tiff)"
        case .quality: return "Lossy quality for JPEG/HEIC/HEVC/H.264 (0.1 to 1.0)"
        case .tileSize: return "Override tile size in pixels (auto, 256, 512)"
        case .tileOverlap: return "Tile overlap in pixels for seam feathering (8 to 64)"
        case .compute: return "Core ML compute units (all, cpuAndGPU, cpuAndNeuralEngine, cpuOnly)"
        case .suffix: return "Filename suffix when no explicit output path is given"
        case .preserveMetadata: return "Copy EXIF/IPTC/GPS metadata to output (true or false)"
        case .customModelsDir: return "Optional directory for user Core ML models"
        case .videoEngine: return "Video upscaling engine (auto, apple, coreml)"
        case .videoCodec: return "Video output codec (hevc, h264, prores)"
        case .videoFPS: return "Video frame generation target (source, 2x, 4x, 60, 120)"
        case .quickAction: return "Finder Quick Action click behavior (sheet, instant, app)"
        }
    }
}

public struct UpsclrConfig: Codable, Equatable, Sendable {
    public var preset: UpscalePreset
    public var scale: Int
    public var format: OutputFormat
    public var quality: Double
    public var tileSize: Int?
    public var tileOverlap: Int
    public var compute: ComputePreference
    public var outputSuffix: String
    public var preserveMetadata: Bool
    public var customModelsDir: String?
    public var videoEngine: VideoEnginePreference
    public var videoCodec: VideoCodec
    public var videoFPS: FrameRateTarget
    public var quickActionBehavior: QuickActionBehavior

    public static let `default` = UpsclrConfig(
        preset: .auto,
        scale: 2,
        format: .same,
        quality: 0.92,
        tileSize: nil,
        tileOverlap: 24,
        compute: .all,
        outputSuffix: "_upscaled",
        preserveMetadata: true,
        customModelsDir: nil,
        videoEngine: .auto,
        videoCodec: .hevc,
        videoFPS: .source,
        quickActionBehavior: .sheet
    )

    public init(
        preset: UpscalePreset = .auto,
        scale: Int = 2,
        format: OutputFormat = .same,
        quality: Double = 0.92,
        tileSize: Int? = nil,
        tileOverlap: Int = 24,
        compute: ComputePreference = .all,
        outputSuffix: String = "_upscaled",
        preserveMetadata: Bool = true,
        customModelsDir: String? = nil,
        videoEngine: VideoEnginePreference = .auto,
        videoCodec: VideoCodec = .hevc,
        videoFPS: FrameRateTarget = .source,
        quickActionBehavior: QuickActionBehavior = .sheet
    ) {
        self.preset = preset
        self.scale = scale
        self.format = format
        self.quality = quality
        self.tileSize = tileSize
        self.tileOverlap = tileOverlap
        self.compute = compute
        self.outputSuffix = outputSuffix
        self.preserveMetadata = preserveMetadata
        self.customModelsDir = customModelsDir
        self.videoEngine = videoEngine
        self.videoCodec = videoCodec
        self.videoFPS = videoFPS
        self.quickActionBehavior = quickActionBehavior
    }

    private enum CodingKeys: String, CodingKey {
        case preset
        case scale
        case format
        case quality
        case tileSize
        case tileOverlap
        case compute
        case outputSuffix
        case preserveMetadata
        case customModelsDir
        case videoEngine
        case videoCodec
        case videoFPS
        case quickActionBehavior
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let def = UpsclrConfig.default
        self.preset = try c.decodeIfPresent(UpscalePreset.self, forKey: .preset) ?? def.preset
        self.scale = try c.decodeIfPresent(Int.self, forKey: .scale) ?? def.scale
        self.format = try c.decodeIfPresent(OutputFormat.self, forKey: .format) ?? def.format
        self.quality = try c.decodeIfPresent(Double.self, forKey: .quality) ?? def.quality
        self.tileSize = try c.decodeIfPresent(Int.self, forKey: .tileSize)
        self.tileOverlap = try c.decodeIfPresent(Int.self, forKey: .tileOverlap) ?? def.tileOverlap
        self.compute = try c.decodeIfPresent(ComputePreference.self, forKey: .compute) ?? def.compute
        self.outputSuffix = try c.decodeIfPresent(String.self, forKey: .outputSuffix) ?? def.outputSuffix
        self.preserveMetadata = try c.decodeIfPresent(Bool.self, forKey: .preserveMetadata) ?? def.preserveMetadata
        self.customModelsDir = try c.decodeIfPresent(String.self, forKey: .customModelsDir)
        self.videoEngine = try c.decodeIfPresent(VideoEnginePreference.self, forKey: .videoEngine) ?? def.videoEngine
        self.videoCodec = try c.decodeIfPresent(VideoCodec.self, forKey: .videoCodec) ?? def.videoCodec
        self.videoFPS = try c.decodeIfPresent(FrameRateTarget.self, forKey: .videoFPS) ?? def.videoFPS
        self.quickActionBehavior = try c.decodeIfPresent(QuickActionBehavior.self, forKey: .quickActionBehavior) ?? def.quickActionBehavior
    }

    public func stringValue(for key: ConfigKey) -> String {
        switch key {
        case .preset: return preset.rawValue
        case .scale: return "\(scale)"
        case .format: return format.rawValue
        case .quality: return String(format: "%.2f", quality)
        case .tileSize: return tileSize.map(String.init) ?? "auto"
        case .tileOverlap: return "\(tileOverlap)"
        case .compute: return compute.rawValue
        case .suffix: return outputSuffix
        case .preserveMetadata: return preserveMetadata ? "true" : "false"
        case .customModelsDir: return customModelsDir ?? ""
        case .videoEngine: return videoEngine.rawValue
        case .videoCodec: return videoCodec.rawValue
        case .videoFPS: return videoFPS.rawString
        case .quickAction: return quickActionBehavior.rawValue
        }
    }

    public mutating func set(value: String, for key: ConfigKey) throws {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        switch key {
        case .preset:
            guard let parsed = UpscalePreset(rawValue: trimmed.lowercased()) else {
                throw UpsclrError.invalidConfigValue(
                    key: key.rawValue,
                    value: trimmed,
                    allowed: UpscalePreset.allCases.map(\.rawValue).joined(separator: ", ")
                )
            }
            preset = parsed

        case .scale:
            let cleaned = trimmed.lowercased().replacingOccurrences(of: "x", with: "")
            guard let parsed = Int(cleaned), parsed == 2 || parsed == 4 else {
                throw UpsclrError.invalidConfigValue(key: key.rawValue, value: trimmed, allowed: "2, 4")
            }
            scale = parsed

        case .format:
            let normalized = trimmed.lowercased() == "jpg" ? "jpeg" : trimmed.lowercased()
            guard let parsed = OutputFormat(rawValue: normalized) else {
                throw UpsclrError.invalidConfigValue(
                    key: key.rawValue,
                    value: trimmed,
                    allowed: OutputFormat.allCases.map(\.rawValue).joined(separator: ", ")
                )
            }
            format = parsed

        case .quality:
            guard let parsed = Double(trimmed), (0.1...1.0).contains(parsed) else {
                throw UpsclrError.invalidConfigValue(key: key.rawValue, value: trimmed, allowed: "0.1 to 1.0")
            }
            quality = parsed

        case .tileSize:
            if trimmed.lowercased() == "auto" || trimmed.isEmpty {
                tileSize = nil
            } else if let parsed = Int(trimmed), parsed == 256 || parsed == 512 {
                tileSize = parsed
            } else {
                throw UpsclrError.invalidConfigValue(key: key.rawValue, value: trimmed, allowed: "auto, 256, 512")
            }

        case .tileOverlap:
            guard let parsed = Int(trimmed), (8...64).contains(parsed) else {
                throw UpsclrError.invalidConfigValue(key: key.rawValue, value: trimmed, allowed: "8 to 64")
            }
            tileOverlap = parsed

        case .compute:
            guard let parsed = ComputePreference(rawValue: trimmed) else {
                throw UpsclrError.invalidConfigValue(
                    key: key.rawValue,
                    value: trimmed,
                    allowed: ComputePreference.allCases.map(\.rawValue).joined(separator: ", ")
                )
            }
            compute = parsed

        case .suffix:
            outputSuffix = trimmed

        case .preserveMetadata:
            switch trimmed.lowercased() {
            case "true", "1", "yes", "on": preserveMetadata = true
            case "false", "0", "no", "off": preserveMetadata = false
            default:
                throw UpsclrError.invalidConfigValue(key: key.rawValue, value: trimmed, allowed: "true, false")
            }

        case .customModelsDir:
            customModelsDir = trimmed.isEmpty ? nil : (trimmed as NSString).expandingTildeInPath

        case .videoEngine:
            guard let parsed = VideoEnginePreference(rawValue: trimmed.lowercased()) else {
                throw UpsclrError.invalidConfigValue(
                    key: key.rawValue,
                    value: trimmed,
                    allowed: VideoEnginePreference.allCases.map(\.rawValue).joined(separator: ", ")
                )
            }
            videoEngine = parsed

        case .videoCodec:
            guard let parsed = VideoCodec(rawValue: trimmed.lowercased()) else {
                throw UpsclrError.invalidConfigValue(
                    key: key.rawValue,
                    value: trimmed,
                    allowed: VideoCodec.allCases.map(\.rawValue).joined(separator: ", ")
                )
            }
            videoCodec = parsed

        case .videoFPS:
            guard let parsed = FrameRateTarget(parsing: trimmed) else {
                throw UpsclrError.invalidConfigValue(
                    key: key.rawValue,
                    value: trimmed,
                    allowed: "source, 2x, 4x, or target fps (12 to 240)"
                )
            }
            videoFPS = parsed

        case .quickAction:
            guard let parsed = QuickActionBehavior(rawValue: trimmed.lowercased()) else {
                throw UpsclrError.invalidConfigValue(
                    key: key.rawValue,
                    value: trimmed,
                    allowed: QuickActionBehavior.allCases.map(\.rawValue).joined(separator: ", ")
                )
            }
            quickActionBehavior = parsed
        }
    }

    public mutating func unset(key: ConfigKey) {
        let def = UpsclrConfig.default
        switch key {
        case .preset: preset = def.preset
        case .scale: scale = def.scale
        case .format: format = def.format
        case .quality: quality = def.quality
        case .tileSize: tileSize = def.tileSize
        case .tileOverlap: tileOverlap = def.tileOverlap
        case .compute: compute = def.compute
        case .suffix: outputSuffix = def.outputSuffix
        case .preserveMetadata: preserveMetadata = def.preserveMetadata
        case .customModelsDir: customModelsDir = def.customModelsDir
        case .videoEngine: videoEngine = def.videoEngine
        case .videoCodec: videoCodec = def.videoCodec
        case .videoFPS: videoFPS = def.videoFPS
        case .quickAction: quickActionBehavior = def.quickActionBehavior
        }
    }
}

public struct ConfigStore: Sendable {
    public let fileURL: URL

    public init(fileURL: URL? = nil) {
        self.fileURL = fileURL ?? Self.defaultConfigURL()
    }

    public static func defaultConfigURL() -> URL {
        if let env = ProcessInfo.processInfo.environment["UPSCLR_CONFIG_PATH"], !env.isEmpty {
            return URL(fileURLWithPath: (env as NSString).expandingTildeInPath)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/upsclr/config.json")
    }

    public func load() -> UpsclrConfig {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode(UpsclrConfig.self, from: data)
        else {
            return .default
        }
        return decoded
    }

    public func save(_ config: UpsclrConfig) throws {
        let fm = FileManager.default
        let dir = fileURL.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(config)
        data.append(0x0A)
        try data.write(to: fileURL, options: .atomic)
    }

    public func reset() throws -> UpsclrConfig {
        try save(.default)
        return .default
    }
}
