import CoreGraphics
import CoreML
import Foundation

public struct TargetSize: Equatable, Sendable {
    public let width: Int?
    public let height: Int?
    public let maxEdge: Int?

    public init(width: Int? = nil, height: Int? = nil, maxEdge: Int? = nil) {
        self.width = width
        self.height = height
        self.maxEdge = maxEdge
    }

    public var isSpecified: Bool {
        width != nil || height != nil || maxEdge != nil
    }

    public func resolvedDimensions(inputWidth: Int, inputHeight: Int, fallbackScale: Int) throws -> (width: Int, height: Int) {
        if let w = width, w <= 0 { throw UpsclrError.invalidDimensions("width must be > 0") }
        if let h = height, h <= 0 { throw UpsclrError.invalidDimensions("height must be > 0") }
        if let m = maxEdge, m <= 0 { throw UpsclrError.invalidDimensions("max-edge must be > 0") }

        if let w = width, let h = height {
            return (w, h)
        }
        if let w = width {
            let h = max(1, Int((Double(inputHeight) * Double(w) / Double(inputWidth)).rounded()))
            return (w, h)
        }
        if let h = height {
            let w = max(1, Int((Double(inputWidth) * Double(h) / Double(inputHeight)).rounded()))
            return (w, h)
        }
        if let m = maxEdge {
            let longest = max(inputWidth, inputHeight)
            let ratio = Double(m) / Double(longest)
            let w = max(1, Int((Double(inputWidth) * ratio).rounded()))
            let h = max(1, Int((Double(inputHeight) * ratio).rounded()))
            return (w, h)
        }
        return (inputWidth * fallbackScale, inputHeight * fallbackScale)
    }
}

public struct UpscaleOptions: Sendable {
    public var preset: UpscalePreset
    public var scale: Int
    public var modelID: String?
    public var targetSize: TargetSize
    public var format: OutputFormat
    public var quality: Double
    public var tileSize: Int?
    public var tileOverlap: Int
    public var compute: ComputePreference
    public var preserveMetadata: Bool

    public init(
        preset: UpscalePreset = .auto,
        scale: Int = 2,
        modelID: String? = nil,
        targetSize: TargetSize = TargetSize(),
        format: OutputFormat = .same,
        quality: Double = 0.92,
        tileSize: Int? = nil,
        tileOverlap: Int = 24,
        compute: ComputePreference = .all,
        preserveMetadata: Bool = true
    ) {
        self.preset = preset
        self.scale = scale
        self.modelID = modelID
        self.targetSize = targetSize
        self.format = format
        self.quality = quality
        self.tileSize = tileSize
        self.tileOverlap = tileOverlap
        self.compute = compute
        self.preserveMetadata = preserveMetadata
    }

    public init(config: UpsclrConfig) {
        self.preset = config.preset
        self.scale = config.scale
        self.modelID = nil
        self.targetSize = TargetSize()
        self.format = config.format
        self.quality = config.quality
        self.tileSize = config.tileSize
        self.tileOverlap = config.tileOverlap
        self.compute = config.compute
        self.preserveMetadata = config.preserveMetadata
    }
}

public struct UpscaleProgress: Sendable {
    public let stage: String
    public let completedTiles: Int
    public let totalTiles: Int
    public let fraction: Double

    public init(stage: String, completedTiles: Int, totalTiles: Int, fraction: Double) {
        self.stage = stage
        self.completedTiles = completedTiles
        self.totalTiles = totalTiles
        self.fraction = fraction
    }
}

public struct UpscaleResult: @unchecked Sendable {
    public let image: CGImage
    public let colorSpace: CGColorSpace
    public let metadata: [String: Any]
    public let resolvedFormat: OutputFormat
    public let resolvedPreset: UpscalePreset
    public let classificationReason: String?
    public let inputWidth: Int
    public let inputHeight: Int
    public let outputWidth: Int
    public let outputHeight: Int
    public let model: ModelDescriptor
    public let tileSizeUsed: Int
    public let tileCount: Int
    public let elapsedSeconds: Double
    public let outputURL: URL?
}

public struct UpscaleFileSummary: Codable, Sendable {
    public let inputPath: String
    public let outputPath: String
    public let modelID: String
    public let modelName: String
    public let preset: String
    public let resolvedPreset: String
    public let classificationReason: String?
    public let inputWidth: Int
    public let inputHeight: Int
    public let outputWidth: Int
    public let outputHeight: Int
    public let format: String
    public let tileSize: Int
    public let tiles: Int
    public let elapsedSeconds: Double
    public let outputBytes: Int64
}

public actor UpscaleEngine {
    private struct CacheKey: Hashable {
        let modelPath: String
        let compute: ComputePreference
    }

    private let registry: ModelRegistry
    private var modelCache: [CacheKey: MLModel] = [:]

    public init(registry: ModelRegistry = ModelRegistry()) {
        self.registry = registry
    }

    public func clearCache() {
        modelCache.removeAll()
    }

    public func upscale(
        loaded: LoadedImage,
        options: UpscaleOptions,
        onProgress: (@Sendable (UpscaleProgress) -> Void)? = nil
    ) async throws -> UpscaleResult {
        let start = CFAbsoluteTimeGetCurrent()
        try Task.checkCancellation()

        guard options.scale == 2 || options.scale == 4 || options.modelID != nil || options.targetSize.isSpecified else {
            throw UpsclrError.invalidScale(options.scale)
        }

        let desiredDims = try options.targetSize.resolvedDimensions(
            inputWidth: loaded.width,
            inputHeight: loaded.height,
            fallbackScale: options.scale
        )
        let effectiveScaleNeeded: Int = {
            if options.targetSize.isSpecified {
                let ratio = max(
                    Double(desiredDims.width) / Double(loaded.width),
                    Double(desiredDims.height) / Double(loaded.height)
                )
                return ratio <= 2.0 ? 2 : 4
            }
            return options.scale
        }()

        let classification: ImageClassification? = (options.preset == .auto && options.modelID == nil)
            ? ImageClassifier.classify(loaded)
            : nil
        let effectivePreset = classification?.recommendedPreset ?? options.preset

        let descriptor = try registry.resolveModel(
            preset: effectivePreset,
            requestedScale: effectiveScaleNeeded,
            explicitModelID: options.modelID
        )

        onProgress?(UpscaleProgress(stage: "Loading \(descriptor.displayName)", completedTiles: 0, totalTiles: 1, fraction: 0.05))
        let effectiveCompute = (options.compute == .all) ? (descriptor.preferredCompute ?? .all) : options.compute
        let mlModel = try loadMLModel(for: descriptor, compute: effectiveCompute)

        try Task.checkCancellation()
        onProgress?(UpscaleProgress(stage: "Preparing image", completedTiles: 0, totalTiles: 1, fraction: 0.1))

        let planar = try ImageIOHelper.extractPlanarRGBAndAlpha(
            from: loaded.cgImage,
            colorSpace: loaded.colorSpace
        )

        let tileSize = chooseTileSize(
            for: descriptor,
            requested: options.tileSize,
            imageWidth: loaded.width,
            imageHeight: loaded.height
        )

        let processed = try TileProcessor.upscalePlanarRGB(
            inputRGB: planar.rgb,
            width: planar.width,
            height: planar.height,
            model: mlModel,
            scale: descriptor.scale,
            tileSize: tileSize,
            overlap: options.tileOverlap,
            onTileComplete: { done, total in
                let frac = 0.12 + 0.80 * (Double(done) / Double(max(total, 1)))
                onProgress?(UpscaleProgress(
                    stage: "Upscaling tile \(done)/\(total)",
                    completedTiles: done,
                    totalTiles: total,
                    fraction: frac
                ))
            }
        )

        try Task.checkCancellation()
        onProgress?(UpscaleProgress(stage: "Finalizing image", completedTiles: processed.tileCount, totalTiles: processed.tileCount, fraction: 0.95))

        let upscaledAlpha: [Float]? = planar.alpha.map {
            ImageIOHelper.upscaleAlpha(
                $0,
                srcWidth: planar.width,
                srcHeight: planar.height,
                dstWidth: processed.outWidth,
                dstHeight: processed.outHeight
            )
        }

        var finalImage = try ImageIOHelper.makeCGImage(
            planarRGB: processed.rgb,
            width: processed.outWidth,
            height: processed.outHeight,
            alpha: upscaledAlpha,
            colorSpace: loaded.colorSpace
        )

        // Apply crisp Lanczos post-resize when target size differs from native model scale
        // (e.g. photo 2x supersampling from 4x model, or explicit --width/--height/--max-edge).
        let finalTargetW = options.modelID != nil && !options.targetSize.isSpecified
            ? processed.outWidth
            : desiredDims.width
        let finalTargetH = options.modelID != nil && !options.targetSize.isSpecified
            ? processed.outHeight
            : desiredDims.height

        if finalImage.width != finalTargetW || finalImage.height != finalTargetH {
            finalImage = try ImageIOHelper.resizeLanczos(
                finalImage,
                targetWidth: finalTargetW,
                targetHeight: finalTargetH,
                colorSpace: loaded.colorSpace
            )
        }

        let resolvedFormat = options.format.resolved(forInputType: loaded.sourceType, hasAlpha: loaded.hasAlpha)
        let elapsed = CFAbsoluteTimeGetCurrent() - start
        onProgress?(UpscaleProgress(stage: "Done", completedTiles: processed.tileCount, totalTiles: processed.tileCount, fraction: 1.0))

        return UpscaleResult(
            image: finalImage,
            colorSpace: loaded.colorSpace,
            metadata: loaded.metadata,
            resolvedFormat: resolvedFormat,
            resolvedPreset: descriptor.preset,
            classificationReason: classification?.reason,
            inputWidth: loaded.width,
            inputHeight: loaded.height,
            outputWidth: finalImage.width,
            outputHeight: finalImage.height,
            model: descriptor,
            tileSizeUsed: tileSize,
            tileCount: processed.tileCount,
            elapsedSeconds: elapsed,
            outputURL: nil
        )
    }

    public func upscaleFile(
        inputURL: URL,
        outputURL: URL?,
        outputSuffix: String = "_upscaled",
        overwrite: Bool = false,
        options: UpscaleOptions,
        onProgress: (@Sendable (UpscaleProgress) -> Void)? = nil
    ) async throws -> UpscaleFileSummary {
        let loaded = try ImageIOHelper.load(from: inputURL)
        let result = try await upscale(loaded: loaded, options: options, onProgress: onProgress)

        let destination = Self.resolveOutputURL(
            inputURL: inputURL,
            explicitOutput: outputURL,
            resolvedFormat: result.resolvedFormat,
            suffix: outputSuffix
        )

        let saveFormat: OutputFormat = {
            guard options.format == .same, outputURL != nil else { return result.resolvedFormat }
            switch destination.pathExtension.lowercased() {
            case "png": return .png
            case "jpg", "jpeg": return .jpeg
            case "heic", "heif": return .heic
            case "tif", "tiff": return .tiff
            default: return result.resolvedFormat
            }
        }()

        if !overwrite && FileManager.default.fileExists(atPath: destination.path) {
            throw UpsclrError.fileAlreadyExists(destination)
        }

        try ImageIOHelper.save(
            result.image,
            to: destination,
            format: saveFormat,
            quality: options.quality,
            originalMetadata: result.metadata,
            preserveMetadata: options.preserveMetadata
        )

        let bytes = (try? FileManager.default.attributesOfItem(atPath: destination.path)[.size] as? NSNumber)?.int64Value ?? 0

        return UpscaleFileSummary(
            inputPath: inputURL.path,
            outputPath: destination.path,
            modelID: result.model.id,
            modelName: result.model.displayName,
            preset: options.preset.rawValue,
            resolvedPreset: result.resolvedPreset.rawValue,
            classificationReason: result.classificationReason,
            inputWidth: result.inputWidth,
            inputHeight: result.inputHeight,
            outputWidth: result.outputWidth,
            outputHeight: result.outputHeight,
            format: saveFormat.rawValue,
            tileSize: result.tileSizeUsed,
            tiles: result.tileCount,
            elapsedSeconds: (result.elapsedSeconds * 1000).rounded() / 1000,
            outputBytes: bytes
        )
    }

    public static func resolveOutputURL(
        inputURL: URL,
        explicitOutput: URL?,
        resolvedFormat: OutputFormat,
        suffix: String
    ) -> URL {
        let ext = resolvedFormat.fileExtension ?? "png"
        let baseName = inputURL.deletingPathExtension().lastPathComponent

        if let explicitOutput {
            var isDir: ObjCBool = false
            let existsAsDir = FileManager.default.fileExists(atPath: explicitOutput.path, isDirectory: &isDir) && isDir.boolValue
            let looksLikeDir = explicitOutput.hasDirectoryPath || (explicitOutput.pathExtension.isEmpty && existsAsDir)
            if existsAsDir || looksLikeDir {
                return explicitOutput.appendingPathComponent("\(baseName)\(suffix).\(ext)")
            }
            return explicitOutput
        }

        return inputURL
            .deletingLastPathComponent()
            .appendingPathComponent("\(baseName)\(suffix).\(ext)")
    }

    private func chooseTileSize(
        for descriptor: ModelDescriptor,
        requested: Int?,
        imageWidth: Int,
        imageHeight: Int
    ) -> Int {
        if let requested {
            return descriptor.nearestSupportedTileSize(requested: requested)
        }
        // Automatically use smaller tile size (256) when image fits inside 256px to avoid wasted padding
        let maxSide = max(imageWidth, imageHeight)
        if maxSide <= 256, descriptor.tileSizes.contains(256) {
            return 256
        }
        return descriptor.defaultTileSize
    }

    private func loadMLModel(for descriptor: ModelDescriptor, compute: ComputePreference) throws -> MLModel {
        let key = CacheKey(modelPath: descriptor.modelURL.path, compute: compute)
        if let cached = modelCache[key] {
            return cached
        }

        let compiledURL: URL
        if descriptor.modelURL.pathExtension.lowercased() == "mlpackage" {
            compiledURL = try compileCachedPackage(at: descriptor.modelURL)
        } else {
            compiledURL = descriptor.modelURL
        }

        let config = MLModelConfiguration()
        config.computeUnits = compute.mlComputeUnits
        let model = try MLModel(contentsOf: compiledURL, configuration: config)
        modelCache[key] = model
        return model
    }

    private func compileCachedPackage(at packageURL: URL) throws -> URL {
        let fm = FileManager.default
        let cacheBase = fm.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        let cacheDir = cacheBase.appendingPathComponent("\(UpsclrInfo.bundleIdentifier)/CompiledModels", isDirectory: true)
        try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)

        let name = packageURL.deletingPathExtension().lastPathComponent
        let target = cacheDir.appendingPathComponent("\(name).mlmodelc", isDirectory: true)
        if fm.fileExists(atPath: target.path) {
            return target
        }

        let tmpCompiled = try MLModel.compileModel(at: packageURL)
        defer { try? fm.removeItem(at: tmpCompiled) }
        try fm.copyItem(at: tmpCompiled, to: target)
        return target
    }
}
