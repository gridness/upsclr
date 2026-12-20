import CoreML
import Foundation
import UniformTypeIdentifiers

public enum UpscalePreset: String, Codable, CaseIterable, Sendable {
    case auto
    case universal
    case photo
    case art

    public var displayName: String {
        switch self {
        case .auto: return "Auto"
        case .universal: return "Universal"
        case .photo: return "Photo"
        case .art: return "Art"
        }
    }

    public var summary: String {
        switch self {
        case .auto:
            return "Inspects each image offline and picks Photo, Art, or Universal automatically."
        case .universal:
            return "Balanced fast upscaling for mixed photos, web graphics, and digital art."
        case .photo:
            return "High-fidelity photo restoration keeping natural grain and depth of field."
        case .art:
            return "Crisp lineart and smooth flat colors for illustrations, anime, and icons."
        }
    }
}

public enum OutputFormat: String, Codable, CaseIterable, Sendable {
    case same
    case png
    case jpeg
    case heic
    case tiff

    public var displayName: String {
        switch self {
        case .same: return "Match Input"
        case .png: return "PNG"
        case .jpeg: return "JPEG"
        case .heic: return "HEIC"
        case .tiff: return "TIFF"
        }
    }

    public var fileExtension: String? {
        switch self {
        case .same: return nil
        case .png: return "png"
        case .jpeg: return "jpg"
        case .heic: return "heic"
        case .tiff: return "tiff"
        }
    }

    public var utType: UTType? {
        switch self {
        case .same: return nil
        case .png: return .png
        case .jpeg: return .jpeg
        case .heic: return .heic
        case .tiff: return .tiff
        }
    }

    public var supportsLossyQuality: Bool {
        switch self {
        case .jpeg, .heic: return true
        case .same, .png, .tiff: return false
        }
    }

    public func resolved(forInputType inputType: UTType?, hasAlpha: Bool) -> OutputFormat {
        guard self == .same else { return self }
        if let inputType {
            if inputType.conforms(to: .png) { return .png }
            if inputType.conforms(to: .jpeg) { return hasAlpha ? .png : .jpeg }
            if inputType.conforms(to: .heic) || inputType.conforms(to: .heif) { return .heic }
            if inputType.conforms(to: .tiff) { return .tiff }
        }
        return .png
    }
}

public enum ComputePreference: String, Codable, CaseIterable, Sendable {
    case all
    case cpuAndGPU
    case cpuAndNeuralEngine
    case cpuOnly

    public var displayName: String {
        switch self {
        case .all: return "Auto (ANE + GPU)"
        case .cpuAndGPU: return "GPU + CPU"
        case .cpuAndNeuralEngine: return "Neural Engine + CPU"
        case .cpuOnly: return "CPU Only"
        }
    }

    public var mlComputeUnits: MLComputeUnits {
        switch self {
        case .all: return .all
        case .cpuAndGPU: return .cpuAndGPU
        case .cpuAndNeuralEngine: return .cpuAndNeuralEngine
        case .cpuOnly: return .cpuOnly
        }
    }
}

public struct ModelDescriptor: Codable, Identifiable, Hashable, Sendable {
    public let id: String
    public let displayName: String
    public let preset: UpscalePreset
    public let scale: Int
    public let architecture: String
    public let tileSizes: [Int]
    public let defaultTileSize: Int
    public let preferredCompute: ComputePreference?
    public let license: String
    public let author: String
    public let sourceURL: String
    public let description: String
    public let isCustom: Bool
    public let modelURL: URL
    public let sizeBytes: Int64

    public init(
        id: String,
        displayName: String,
        preset: UpscalePreset,
        scale: Int,
        architecture: String,
        tileSizes: [Int],
        defaultTileSize: Int,
        preferredCompute: ComputePreference? = nil,
        license: String,
        author: String,
        sourceURL: String,
        description: String,
        isCustom: Bool,
        modelURL: URL,
        sizeBytes: Int64
    ) {
        self.id = id
        self.displayName = displayName
        self.preset = preset
        self.scale = scale
        self.architecture = architecture
        self.tileSizes = tileSizes
        self.defaultTileSize = defaultTileSize
        self.preferredCompute = preferredCompute
        self.license = license
        self.author = author
        self.sourceURL = sourceURL
        self.description = description
        self.isCustom = isCustom
        self.modelURL = modelURL
        self.sizeBytes = sizeBytes
    }

    public func nearestSupportedTileSize(requested: Int?) -> Int {
        guard !tileSizes.isEmpty else { return defaultTileSize }
        guard let requested else { return defaultTileSize }
        if tileSizes.contains(requested) { return requested }
        return tileSizes.min(by: { abs($0 - requested) < abs($1 - requested) }) ?? defaultTileSize
    }
}

private struct ManifestFile: Codable {
    let version: String
    let models: [ManifestEntry]
}

private struct ManifestEntry: Codable {
    let id: String
    let displayName: String
    let preset: String
    let scale: Int
    let architecture: String
    let tileSizes: [Int]
    let defaultTileSize: Int
    let preferredCompute: String?
    let license: String
    let author: String
    let sourceURL: String
    let description: String
}

public enum UpsclrError: LocalizedError, Sendable {
    case imageLoadFailed(URL)
    case imageSaveFailed(URL, String)
    case videoError(String)
    case modelNotFound(String)
    case noModelsAvailable([String])
    case invalidScale(Int)
    case invalidConfigKey(String)
    case invalidConfigValue(key: String, value: String, allowed: String)
    case invalidDimensions(String)
    case coreMLError(String)
    case cancelled
    case fileAlreadyExists(URL)

    public var errorDescription: String? {
        switch self {
        case .imageLoadFailed(let url):
            return "Could not decode image at \(url.path)."
        case .imageSaveFailed(let url, let reason):
            return "Could not save image to \(url.path): \(reason)"
        case .videoError(let reason):
            return "Video processing failed: \(reason)"
        case .modelNotFound(let id):
            return "Model '\(id)' not found. Run 'upsclr models list' to see installed models."
        case .noModelsAvailable(let searched):
            return "No Core ML models found. Searched: \(searched.joined(separator: ", ")). Run 'just models' to build bundled models."
        case .invalidScale(let scale):
            return "Unsupported scale \(scale)x. Supported scales are 2 and 4 (or 1 for video frame generation only)."
        case .invalidConfigKey(let key):
            return "Unknown config key '\(key)'."
        case .invalidConfigValue(let key, let value, let allowed):
            return "Invalid value '\(value)' for '\(key)'. Allowed: \(allowed)."
        case .invalidDimensions(let msg):
            return "Invalid output dimensions: \(msg)"
        case .coreMLError(let msg):
            return "Core ML inference failed: \(msg)"
        case .cancelled:
            return "Upscaling cancelled."
        case .fileAlreadyExists(let url):
            return "Output already exists at \(url.path). Pass --overwrite to replace it."
        }
    }
}

public struct ModelRegistry: Sendable {
    public let bundledSearchPaths: [URL]
    public let customModelsDirectory: URL

    public init(
        bundledSearchPaths: [URL]? = nil,
        customModelsDirectory: URL? = nil
    ) {
        self.bundledSearchPaths = bundledSearchPaths ?? Self.defaultBundledSearchPaths()
        self.customModelsDirectory = customModelsDirectory ?? Self.defaultCustomModelsDirectory()
    }

    public static func defaultCustomModelsDirectory() -> URL {
        if let env = ProcessInfo.processInfo.environment["UPSCLR_CUSTOM_MODELS_DIR"], !env.isEmpty {
            return URL(fileURLWithPath: (env as NSString).expandingTildeInPath, isDirectory: true)
        }
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return appSupport
            .appendingPathComponent("Upsclr", isDirectory: true)
            .appendingPathComponent("Models", isDirectory: true)
    }

    public static func defaultBundledSearchPaths() -> [URL] {
        var paths: [URL] = []
        let env = ProcessInfo.processInfo.environment

        if let envDir = env["UPSCLR_MODELS_DIR"], !envDir.isEmpty {
            paths.append(URL(fileURLWithPath: (envDir as NSString).expandingTildeInPath, isDirectory: true))
        }

        // 1. Inside an .app bundle: Contents/Resources/Models
        if let resourceURL = Bundle.main.resourceURL {
            paths.append(resourceURL.appendingPathComponent("Models", isDirectory: true))
        }

        // 2. Relative to resolved executable path (handles symlinked ~/.local/bin/upsclr -> Upsclr.app/Contents/MacOS/upsclr)
        if let execPath = Bundle.main.executableURL?.resolvingSymlinksInPath() {
            let macOSDir = execPath.deletingLastPathComponent()
            let contentsDir = macOSDir.deletingLastPathComponent()
            paths.append(contentsDir.appendingPathComponent("Resources/Models", isDirectory: true))

            // 3. SwiftPM dev build (.build/debug or .build/arm64-apple-macosx/release -> repo/Resources/Models)
            var cursor = macOSDir
            for _ in 0..<5 {
                paths.append(cursor.appendingPathComponent("Resources/Models", isDirectory: true))
                cursor = cursor.deletingLastPathComponent()
            }
        }

        // 4. Current working directory fallback
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        paths.append(cwd.appendingPathComponent("Resources/Models", isDirectory: true))

        // 5. Installed /Applications/Upsclr.app fallback
        paths.append(URL(fileURLWithPath: "/Applications/Upsclr.app/Contents/Resources/Models", isDirectory: true))

        var seen = Set<String>()
        return paths.filter { seen.insert($0.standardizedFileURL.path).inserted }
    }

    public func listModels() -> [ModelDescriptor] {
        var byID: [String: ModelDescriptor] = [:]
        var orderedIDs: [String] = []

        // Load bundled models from first matching search directory containing manifest or .mlmodelc files
        for dir in bundledSearchPaths {
            let loaded = scanDirectory(dir, isCustom: false)
            if !loaded.isEmpty {
                for m in loaded where byID[m.id] == nil {
                    byID[m.id] = m
                    orderedIDs.append(m.id)
                }
                break
            }
        }

        // Load custom models (can add new IDs or override bundled IDs)
        let custom = scanDirectory(customModelsDirectory, isCustom: true)
        for m in custom {
            if byID[m.id] == nil {
                orderedIDs.append(m.id)
            }
            byID[m.id] = m
        }

        return orderedIDs.compactMap { byID[$0] }
    }

    public func model(id: String) throws -> ModelDescriptor {
        let models = listModels()
        if let found = models.first(where: { $0.id == id }) {
            return found
        }
        if models.isEmpty {
            throw UpsclrError.noModelsAvailable(bundledSearchPaths.map(\.path))
        }
        throw UpsclrError.modelNotFound(id)
    }

    public func resolveModel(
        preset: UpscalePreset,
        requestedScale: Int,
        explicitModelID: String? = nil
    ) throws -> ModelDescriptor {
        let models = listModels()
        guard !models.isEmpty else {
            throw UpsclrError.noModelsAvailable(bundledSearchPaths.map(\.path))
        }

        if let explicitModelID, !explicitModelID.isEmpty {
            guard let match = models.first(where: { $0.id == explicitModelID }) else {
                throw UpsclrError.modelNotFound(explicitModelID)
            }
            return match
        }

        let effectivePreset = preset == .auto ? .universal : preset

        // Exact preset + scale match first
        if let exact = models.first(where: { $0.preset == effectivePreset && $0.scale == requestedScale }) {
            return exact
        }

        // Photo 2x uses photo-4x supersampling (followed by crisp Lanczos 0.5x downscale)
        if effectivePreset == .photo, requestedScale == 2,
           let photo4x = models.first(where: { $0.preset == .photo && $0.scale == 4 })
        {
            return photo4x
        }

        // Any model with the same preset (prefer larger scale so downscaling stays sharp)
        if let samePreset = models
            .filter({ $0.preset == effectivePreset })
            .sorted(by: { $0.scale > $1.scale })
            .first
        {
            return samePreset
        }

        // Fallback to universal with matching scale, then any model
        if let uni = models.first(where: { $0.preset == .universal && $0.scale == requestedScale }) {
            return uni
        }
        return models[0]
    }

    private func scanDirectory(_ directory: URL, isCustom: Bool) -> [ModelDescriptor] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: directory.path) else { return [] }

        var manifestByID: [String: ManifestEntry] = [:]
        var manifestOrder: [String] = []
        let manifestURL = directory.appendingPathComponent("manifest.json")
        if let data = try? Data(contentsOf: manifestURL),
           let manifest = try? JSONDecoder().decode(ManifestFile.self, from: data)
        {
            for entry in manifest.models {
                manifestByID[entry.id] = entry
                manifestOrder.append(entry.id)
            }
        }

        guard let items = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var foundByID: [String: ModelDescriptor] = [:]
        for item in items {
            let ext = item.pathExtension.lowercased()
            guard ext == "mlmodelc" || ext == "mlpackage" else { continue }
            let id = item.deletingPathExtension().lastPathComponent
            // Prefer compiled .mlmodelc over .mlpackage if both exist
            if let existing = foundByID[id], existing.modelURL.pathExtension.lowercased() == "mlmodelc" {
                continue
            }
            let size = Self.directorySize(at: item)
            if let meta = manifestByID[id] {
                foundByID[id] = ModelDescriptor(
                    id: id,
                    displayName: meta.displayName,
                    preset: UpscalePreset(rawValue: meta.preset) ?? .universal,
                    scale: meta.scale,
                    architecture: meta.architecture,
                    tileSizes: meta.tileSizes,
                    defaultTileSize: meta.defaultTileSize,
                    preferredCompute: meta.preferredCompute.flatMap(ComputePreference.init(rawValue:)),
                    license: meta.license,
                    author: meta.author,
                    sourceURL: meta.sourceURL,
                    description: meta.description,
                    isCustom: isCustom,
                    modelURL: item,
                    sizeBytes: size
                )
            } else {
                let inferredScale = id.contains("2x") ? 2 : 4
                let inferredPreset: UpscalePreset = if id.contains("art") || id.contains("anime") {
                    .art
                } else if id.contains("photo") {
                    .photo
                } else {
                    .universal
                }
                foundByID[id] = ModelDescriptor(
                    id: id,
                    displayName: id,
                    preset: inferredPreset,
                    scale: inferredScale,
                    architecture: "Core ML",
                    tileSizes: [256, 512],
                    defaultTileSize: inferredScale == 2 ? 512 : 256,
                    license: "Custom",
                    author: "User",
                    sourceURL: "",
                    description: "Custom Core ML super-resolution model.",
                    isCustom: isCustom,
                    modelURL: item,
                    sizeBytes: size
                )
            }
        }

        var result: [ModelDescriptor] = []
        for id in manifestOrder {
            if let model = foundByID.removeValue(forKey: id) {
                result.append(model)
            }
        }
        result.append(contentsOf: foundByID.values.sorted(by: { $0.id < $1.id }))
        return result
    }

    private static func directorySize(at url: URL) -> Int64 {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
               values.isRegularFile == true,
               let size = values.fileSize
            {
                total += Int64(size)
            }
        }
        return total
    }
}
