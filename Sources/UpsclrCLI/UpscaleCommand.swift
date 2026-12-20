import ArgumentParser
import Foundation
import UpsclrCore

private enum MediaOutputSummary: Encodable {
    case image(UpscaleFileSummary)
    case video(VideoUpscaleSummary)

    func encode(to encoder: Encoder) throws {
        switch self {
        case .image(let summary):
            try summary.encode(to: encoder)
        case .video(let summary):
            try summary.encode(to: encoder)
        }
    }

    var outputPath: String {
        switch self {
        case .image(let s): return s.outputPath
        case .video(let s): return s.outputPath
        }
    }
}

struct UpscaleCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "upscale",
        abstract: "Upscale images or videos (with optional frame generation) locally on Apple Silicon."
    )

    @Argument(
        help: "Input image/video files or directories.",
        completion: .file(extensions: Array(UpsclrInfo.allSupportedExtensions).sorted())
    )
    var inputs: [String]

    @Option(
        name: [.short, .long],
        help: "Output file path (single file) or directory (batch).",
        completion: .file()
    )
    var output: String?

    @Option(
        name: [.short, .long],
        help: "Content preset: auto, universal, photo, or art.",
        completion: .list(UpscalePreset.allCases.map(\.rawValue))
    )
    var preset: UpscalePreset?

    @Option(
        name: [.short, .long],
        help: "Scale factor: 2 or 4 (or 1 for video frame-generation-only).",
        completion: .list(["1", "2", "4"])
    )
    var scale: Int?

    @Option(
        name: [.short, .long],
        help: "Explicit Core ML model ID (overrides preset/scale selection).",
        completion: .custom(DynamicCompletions.modelIDs)
    )
    var model: String?

    @Option(name: .long, help: "Exact target width in pixels (preserves aspect ratio unless --height is also set).")
    var width: Int?

    @Option(name: .long, help: "Exact target height in pixels (preserves aspect ratio unless --width is also set).")
    var height: Int?

    @Option(name: .long, help: "Target length in pixels for the longest edge.")
    var maxEdge: Int?

    @Option(
        name: [.short, .long],
        help: "Image output format: same, png, jpeg, heic, or tiff.",
        completion: .list(OutputFormat.allCases.map(\.rawValue))
    )
    var format: OutputFormat?

    @Option(name: [.short, .long], help: "Lossy compression quality for JPEG/HEIC/HEVC/H.264 (0.1 to 1.0).")
    var quality: Double?

    @Option(
        name: .long,
        help: "Video upscaling engine: auto, apple (VideoToolbox Temporal SR), or coreml.",
        completion: .list(VideoEnginePreference.allCases.map(\.rawValue))
    )
    var videoEngine: VideoEnginePreference?

    @Option(
        name: .long,
        help: "Video frame generation target: source, 2x, 4x, or target fps like 60 or 120.",
        completion: .list(["source", "2x", "4x", "60", "120"])
    )
    var fps: String?

    @Option(
        name: .long,
        help: "Video output codec: hevc, h264, or prores.",
        completion: .list(VideoCodec.allCases.map(\.rawValue))
    )
    var codec: VideoCodec?

    @Flag(name: .long, help: "Drop audio tracks when processing videos (default preserves audio passthrough).")
    var noAudio: Bool = false

    @Flag(name: .long, help: "Strict offline mode: never download Apple's Temporal SR OS model on demand.")
    var offline: Bool = false

    @Option(
        name: .long,
        help: "Override Core ML tile size in pixels (256 or 512).",
        completion: .list(["256", "512"])
    )
    var tileSize: Int?

    @Option(name: .long, help: "Overlap in pixels between Core ML tiles for seam blending (8 to 64).")
    var tileOverlap: Int?

    @Option(
        name: .long,
        help: "Core ML compute units: all, cpuAndGPU, cpuAndNeuralEngine, cpuOnly.",
        completion: .list(ComputePreference.allCases.map(\.rawValue))
    )
    var compute: ComputePreference?

    @Option(name: .long, help: "Filename suffix when saving alongside input or into a folder.")
    var suffix: String?

    @Flag(name: .long, help: "Overwrite existing output files.")
    var overwrite: Bool = false

    @Flag(name: [.short, .long], help: "Scan input directories recursively.")
    var recursive: Bool = false

    @Flag(name: .long, help: "Strip EXIF/IPTC/GPS metadata from image outputs.")
    var noMetadata: Bool = false

    @Flag(name: .long, help: "Output structured JSON result.")
    var json: Bool = false

    @Flag(name: .long, help: "Suppress progress output on stderr.")
    var quiet: Bool = false

    mutating func run() async throws {
        let config = ConfigStore().load()
        let customDir = config.customModelsDir.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let registry = ModelRegistry(customModelsDirectory: customDir)
        let imageEngine = UpscaleEngine(registry: registry)
        let videoEngineActor = VideoUpscaleEngine(registry: registry)

        let parsedFPS: FrameRateTarget
        if let fps {
            guard let parsed = FrameRateTarget(parsing: fps) else {
                throw ValidationError("Invalid --fps value '\(fps)'. Use source, 2x, 4x, or a target fps like 60 or 120.")
            }
            parsedFPS = parsed
        } else {
            parsedFPS = config.videoFPS
        }

        let resolvedFiles = try collectInputFiles(paths: inputs, recursive: recursive)
        guard !resolvedFiles.isEmpty else {
            throw ValidationError("No supported image or video files found in inputs.")
        }

        let explicitOutputURL = output.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
        let treatOutputAsDirectory: Bool = {
            guard let explicitOutputURL else { return false }
            if resolvedFiles.count > 1 { return true }
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: explicitOutputURL.path, isDirectory: &isDir), isDir.boolValue {
                return true
            }
            return explicitOutputURL.hasDirectoryPath || explicitOutputURL.pathExtension.isEmpty
        }()

        let targetSize = TargetSize(width: width, height: height, maxEdge: maxEdge)
        let imageOptions = UpscaleOptions(
            preset: preset ?? config.preset,
            scale: scale ?? config.scale,
            modelID: model,
            targetSize: targetSize,
            format: format ?? config.format,
            quality: quality ?? config.quality,
            tileSize: tileSize ?? config.tileSize,
            tileOverlap: tileOverlap ?? config.tileOverlap,
            compute: compute ?? config.compute,
            preserveMetadata: noMetadata ? false : config.preserveMetadata
        )

        let videoOptions = VideoUpscaleOptions(
            preset: preset ?? config.preset,
            scale: scale ?? config.scale,
            modelID: model,
            targetSize: targetSize,
            engine: videoEngine ?? config.videoEngine,
            frameRateTarget: parsedFPS,
            codec: codec ?? config.videoCodec,
            quality: quality ?? config.quality,
            preserveAudio: !noAudio,
            allowAppleModelDownload: !offline,
            tileSize: tileSize ?? config.tileSize,
            tileOverlap: tileOverlap ?? config.tileOverlap,
            compute: compute ?? config.compute
        )

        let effectiveSuffix = suffix ?? config.outputSuffix
        let showProgress = !quiet && !json
        var outputs: [MediaOutputSummary] = []

        for (idx, fileURL) in resolvedFiles.enumerated() {
            let fileOutputURL: URL? = {
                guard let explicitOutputURL else { return nil }
                if treatOutputAsDirectory {
                    return explicitOutputURL.appendingPathComponent("", isDirectory: true)
                }
                return explicitOutputURL
            }()

            let prefix = resolvedFiles.count > 1 ? "[\(idx + 1)/\(resolvedFiles.count)] " : ""

            if UpsclrInfo.isVideoURL(fileURL) {
                let fileName = fileURL.lastPathComponent
                let progressHandler: (@Sendable (VideoUpscaleProgress) -> Void)?
                if showProgress {
                    progressHandler = { progress in
                        var line = "\r\(prefix)\(fileName): \(progress.stage)"
                        if let pfps = progress.processingFPS, pfps > 0.05 {
                            line += String(format: " (%.1f fps", pfps)
                            if let eta = progress.etaSeconds, eta >= 1.0 {
                                line += String(format: ", ~%.0fs left", eta)
                            }
                            line += ")"
                        }
                        if let data = (line + "   ").data(using: .utf8) {
                            FileHandle.standardError.write(data)
                        }
                    }
                } else {
                    progressHandler = nil
                }
                let summary = try await videoEngineActor.upscaleVideo(
                    inputURL: fileURL,
                    outputURL: fileOutputURL,
                    outputSuffix: effectiveSuffix,
                    overwrite: overwrite,
                    options: videoOptions,
                    onProgress: progressHandler
                )
                outputs.append(.video(summary))

                if showProgress {
                    let fpsTag = summary.frameGenUsed
                        ? String(format: "@%.0f->%.0ffps", summary.inputFPS, summary.outputFPS)
                        : String(format: "@%.0ffps", summary.outputFPS)
                    fputs(
                        "\r\(prefix)\(fileName): \(summary.inputWidth)x\(summary.inputHeight) -> \(summary.outputWidth)x\(summary.outputHeight)\(fpsTag) "
                            + "(\(summary.modelID), \(String(format: "%.2fs", summary.elapsedSeconds)))          \n",
                        stderr
                    )
                }
            } else {
                if showProgress {
                    fputs("\(prefix)\(fileURL.lastPathComponent)... ", stderr)
                    fflush(stderr)
                }

                let summary = try await imageEngine.upscaleFile(
                    inputURL: fileURL,
                    outputURL: fileOutputURL,
                    outputSuffix: effectiveSuffix,
                    overwrite: overwrite,
                    options: imageOptions
                )
                outputs.append(.image(summary))

                if showProgress {
                    fputs(
                        "\(summary.inputWidth)x\(summary.inputHeight) -> \(summary.outputWidth)x\(summary.outputHeight) "
                            + "(\(summary.modelID), \(String(format: "%.2fs", summary.elapsedSeconds)))\n",
                        stderr
                    )
                }
            }
        }

        if json {
            if outputs.count == 1 {
                try CLIJSON.printEncoded(outputs[0])
            } else {
                try CLIJSON.printEncoded(outputs)
            }
        } else {
            for item in outputs {
                print(item.outputPath)
            }
        }
    }

    private func collectInputFiles(paths: [String], recursive: Bool) throws -> [URL] {
        let fm = FileManager.default
        var results: [URL] = []

        for raw in paths {
            let expanded = (raw as NSString).expandingTildeInPath
            let url = URL(fileURLWithPath: expanded).standardizedFileURL
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else {
                throw ValidationError("Input path does not exist: \(raw)")
            }

            if !isDir.boolValue {
                results.append(url)
                continue
            }

            if recursive {
                guard let enumerator = fm.enumerator(
                    at: url,
                    includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles]
                ) else { continue }
                for case let item as URL in enumerator {
                    if UpsclrInfo.isSupportedMediaURL(item) {
                        results.append(item)
                    }
                }
            } else {
                let items = try fm.contentsOfDirectory(
                    at: url,
                    includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles]
                )
                for item in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                    if UpsclrInfo.isSupportedMediaURL(item) {
                        results.append(item)
                    }
                }
            }
        }
        return results
    }
}
