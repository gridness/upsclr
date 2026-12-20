import ArgumentParser
import Foundation
import UpsclrCore

struct UpscaleCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "upscale",
        abstract: "Upscale one or more images or folders offline."
    )

    @Argument(
        help: "Input image files or directories.",
        completion: .file(extensions: Array(UpsclrInfo.supportedExtensions).sorted())
    )
    var inputs: [String]

    @Option(
        name: [.short, .long],
        help: "Output file path (single image) or directory (batch).",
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
        help: "Scale factor: 2 or 4.",
        completion: .list(["2", "4"])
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
        help: "Output format: same, png, jpeg, heic, or tiff.",
        completion: .list(OutputFormat.allCases.map(\.rawValue))
    )
    var format: OutputFormat?

    @Option(name: [.short, .long], help: "Lossy compression quality for JPEG/HEIC (0.1 to 1.0).")
    var quality: Double?

    @Option(
        name: .long,
        help: "Override tile size in pixels (256 or 512).",
        completion: .list(["256", "512"])
    )
    var tileSize: Int?

    @Option(name: .long, help: "Overlap in pixels between tiles for seam blending (8 to 64).")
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

    @Flag(name: .long, help: "Strip EXIF/IPTC/GPS metadata from outputs.")
    var noMetadata: Bool = false

    @Flag(name: .long, help: "Output structured JSON result.")
    var json: Bool = false

    @Flag(name: .long, help: "Suppress progress output on stderr.")
    var quiet: Bool = false

    mutating func run() async throws {
        let config = ConfigStore().load()
        let customDir = config.customModelsDir.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let registry = ModelRegistry(customModelsDirectory: customDir)
        let engine = UpscaleEngine(registry: registry)

        let resolvedFiles = try collectInputFiles(paths: inputs, recursive: recursive)
        guard !resolvedFiles.isEmpty else {
            throw ValidationError("No supported image files found in inputs.")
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

        let options = UpscaleOptions(
            preset: preset ?? config.preset,
            scale: scale ?? config.scale,
            modelID: model,
            targetSize: TargetSize(width: width, height: height, maxEdge: maxEdge),
            format: format ?? config.format,
            quality: quality ?? config.quality,
            tileSize: tileSize ?? config.tileSize,
            tileOverlap: tileOverlap ?? config.tileOverlap,
            compute: compute ?? config.compute,
            preserveMetadata: noMetadata ? false : config.preserveMetadata
        )

        let effectiveSuffix = suffix ?? config.outputSuffix
        let showProgress = !quiet && !json
        var summaries: [UpscaleFileSummary] = []

        for (idx, fileURL) in resolvedFiles.enumerated() {
            let fileOutputURL: URL? = {
                guard let explicitOutputURL else { return nil }
                if treatOutputAsDirectory {
                    return explicitOutputURL.appendingPathComponent("", isDirectory: true)
                }
                return explicitOutputURL
            }()

            if showProgress {
                let prefix = resolvedFiles.count > 1 ? "[\(idx + 1)/\(resolvedFiles.count)] " : ""
                fputs("\(prefix)\(fileURL.lastPathComponent)... ", stderr)
                fflush(stderr)
            }

            let summary = try await engine.upscaleFile(
                inputURL: fileURL,
                outputURL: fileOutputURL,
                outputSuffix: effectiveSuffix,
                overwrite: overwrite,
                options: options
            )
            summaries.append(summary)

            if showProgress {
                fputs(
                    "\(summary.inputWidth)x\(summary.inputHeight) -> \(summary.outputWidth)x\(summary.outputHeight) "
                        + "(\(summary.modelID), \(String(format: "%.2fs", summary.elapsedSeconds)))\n",
                    stderr
                )
            }
        }

        if json {
            if summaries.count == 1 {
                try CLIJSON.printEncoded(summaries[0])
            } else {
                try CLIJSON.printEncoded(summaries)
            }
        } else {
            for s in summaries {
                print(s.outputPath)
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
                    if UpsclrInfo.supportedExtensions.contains(item.pathExtension.lowercased()) {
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
                    if UpsclrInfo.supportedExtensions.contains(item.pathExtension.lowercased()) {
                        results.append(item)
                    }
                }
            }
        }
        return results
    }
}
