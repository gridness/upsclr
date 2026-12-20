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

    public var description: String {
        switch self {
        case .preset: return "Default upscaling preset (auto, universal, photo, art)"
        case .scale: return "Default scale factor (2 or 4)"
        case .format: return "Default output format (same, png, jpeg, heic, tiff)"
        case .quality: return "Lossy quality for JPEG/HEIC (0.1 to 1.0)"
        case .tileSize: return "Override tile size in pixels (auto, 256, 512)"
        case .tileOverlap: return "Tile overlap in pixels for seam feathering (8 to 64)"
        case .compute: return "Core ML compute units (all, cpuAndGPU, cpuAndNeuralEngine, cpuOnly)"
        case .suffix: return "Filename suffix when no explicit output path is given"
        case .preserveMetadata: return "Copy EXIF/IPTC/GPS metadata to output (true or false)"
        case .customModelsDir: return "Optional directory for user Core ML models"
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
        customModelsDir: nil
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
        customModelsDir: String? = nil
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
