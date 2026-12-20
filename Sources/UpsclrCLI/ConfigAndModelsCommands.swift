import ArgumentParser
import Foundation
import UpsclrCore

struct ModelsCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "models",
        abstract: "Inspect bundled Core ML models and Apple VideoToolbox video engines.",
        subcommands: [List.self, Info.self, Dir.self, DownloadAppleSR.self],
        defaultSubcommand: List.self
    )

    struct List: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "List available models.")

        @Flag(name: .long, help: "Output as JSON.")
        var json: Bool = false

        mutating func run() throws {
            let config = ConfigStore().load()
            let customDir = config.customModelsDir.map { URL(fileURLWithPath: $0, isDirectory: true) }
            let registry = ModelRegistry(customModelsDirectory: customDir)
            let models = registry.listModels()

            if json {
                try CLIJSON.printEncoded(models)
                return
            }

            if models.isEmpty {
                print("No models found. Run 'just models' in the repo or add .mlmodelc files to \(registry.customModelsDirectory.path)")
            } else {
                let header = pad("ID", 15) + pad("PRESET", 11) + pad("SCALE", 7) + pad("ARCH", 12) + pad("SIZE", 9) + "NAME"
                print(header)
                print(String(repeating: "-", count: 78))
                for m in models {
                    let sizeMB = String(format: "%.1f MB", Double(m.sizeBytes) / 1_048_576.0)
                    let tag = m.isCustom ? " [custom]" : ""
                    print(
                        pad(m.id, 15)
                            + pad(m.preset.rawValue, 11)
                            + pad("\(m.scale)x", 7)
                            + pad(m.architecture, 12)
                            + pad(sizeMB, 9)
                            + m.displayName + tag
                    )
                }
            }

            let videoCaps = VideoCapabilities.status()
            print("\nVideoToolbox System Engines:")
            print("  apple-vt-sr-4x      Temporal Video SR (<=1080p) : \(videoCaps.appleSuperResolutionModelState.displayName)")
            print("  apple-vt-frc        Frame Rate Conversion (<=8K): \(videoCaps.frameRateConversionSupported ? "Ready" : "Unsupported")")
            if videoCaps.appleSuperResolutionSupported && videoCaps.appleSuperResolutionModelState == .downloadRequired {
                print("  Tip: run 'upsclr models download-apple-sr' to pre-download Apple Temporal SR for offline use.")
            }
        }
    }

    struct DownloadAppleSR: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "download-apple-sr",
            abstract: "Pre-download Apple's macOS Temporal Super-Resolution video model for offline use."
        )

        mutating func run() async throws {
            let before = VideoCapabilities.status()
            if before.appleSuperResolutionModelState == .ready {
                print("Apple Temporal Super-Resolution model is already downloaded and ready.")
                return
            }
            fputs("Downloading Apple Temporal Super-Resolution model...\n", stderr)
            try await VideoCapabilities.downloadAppleSuperResolutionModel { pct in
                fputs(String(format: "\rProgress: %.0f%%   ", pct * 100), stderr)
                fflush(stderr)
            }
            fputs("\rProgress: 100%   \n", stderr)
            print("Apple Temporal Super-Resolution model is ready.")
        }
    }

    struct Info: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Show detailed metadata for one model.")

        @Argument(help: "Model ID.", completion: .custom(DynamicCompletions.modelIDs))
        var id: String

        @Flag(name: .long, help: "Output as JSON.")
        var json: Bool = false

        mutating func run() throws {
            let config = ConfigStore().load()
            let customDir = config.customModelsDir.map { URL(fileURLWithPath: $0, isDirectory: true) }
            let registry = ModelRegistry(customModelsDirectory: customDir)
            let model = try registry.model(id: id)

            if json {
                try CLIJSON.printEncoded(model)
                return
            }

            print("ID:           \(model.id)")
            print("Name:         \(model.displayName)")
            print("Preset:       \(model.preset.rawValue)")
            print("Scale:        \(model.scale)x")
            print("Architecture: \(model.architecture)")
            print("Tile sizes:   \(model.tileSizes.map(String.init).joined(separator: ", ")) (default \(model.defaultTileSize))")
            print("Size:         \(String(format: "%.2f MB", Double(model.sizeBytes) / 1_048_576.0))")
            print("License:      \(model.license)")
            print("Author:       \(model.author)")
            if !model.sourceURL.isEmpty {
                print("Source:       \(model.sourceURL)")
            }
            print("Path:         \(model.modelURL.path)")
            print("Description:  \(model.description)")
        }
    }

    struct Dir: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Print the custom models directory path.")

        mutating func run() {
            let config = ConfigStore().load()
            let dir = config.customModelsDir ?? ModelRegistry.defaultCustomModelsDirectory().path
            print(dir)
        }
    }
}

struct ConfigCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "config",
        abstract: "Read or update shared Upsclr configuration (used by both CLI and app).",
        subcommands: [Show.self, Get.self, Set.self, Unset.self, Reset.self, Path.self],
        defaultSubcommand: Show.self
    )

    struct ShowPayload: Codable {
        let path: String
        let config: UpsclrConfig
    }

    struct Show: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Show all config settings.")

        @Flag(name: .long, help: "Output as JSON.")
        var json: Bool = false

        mutating func run() throws {
            let store = ConfigStore()
            let config = store.load()
            if json {
                try CLIJSON.printEncoded(ShowPayload(path: store.fileURL.path, config: config))
                return
            }
            print("Config file: \(store.fileURL.path)\n")
            for key in ConfigKey.allCases {
                let value = config.stringValue(for: key)
                let display = value.isEmpty ? "(unset)" : value
                print("\(pad(key.rawValue, 20)) \(pad(display, 18)) \(key.description)")
            }
        }
    }

    struct Get: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Print a single config value.")

        @Argument(help: "Config key.", completion: .list(ConfigKey.allCases.map(\.rawValue)))
        var key: ConfigKey

        mutating func run() {
            let config = ConfigStore().load()
            print(config.stringValue(for: key))
        }
    }

    struct Set: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Set a config key to a new value.")

        @Argument(help: "Config key.", completion: .list(ConfigKey.allCases.map(\.rawValue)))
        var key: ConfigKey

        @Argument(help: "New value.", completion: .custom(DynamicCompletions.configValues))
        var value: String

        @Flag(name: .long, help: "Output updated config as JSON.")
        var json: Bool = false

        mutating func run() throws {
            let store = ConfigStore()
            var config = store.load()
            try config.set(value: value, for: key)
            try store.save(config)

            if json {
                try CLIJSON.printEncoded(ShowPayload(path: store.fileURL.path, config: config))
            } else {
                print("\(key.rawValue) = \(config.stringValue(for: key))")
            }
        }
    }

    struct Unset: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Revert a single config key to its default.")

        @Argument(help: "Config key.", completion: .list(ConfigKey.allCases.map(\.rawValue)))
        var key: ConfigKey

        mutating func run() throws {
            let store = ConfigStore()
            var config = store.load()
            config.unset(key: key)
            try store.save(config)
            print("\(key.rawValue) = \(config.stringValue(for: key)) (default)")
        }
    }

    struct Reset: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Reset all config keys to defaults.")

        @Flag(name: .long, help: "Output reset config as JSON.")
        var json: Bool = false

        mutating func run() throws {
            let store = ConfigStore()
            let config = try store.reset()
            if json {
                try CLIJSON.printEncoded(ShowPayload(path: store.fileURL.path, config: config))
            } else {
                print("Reset config at \(store.fileURL.path) to defaults.")
            }
        }
    }

    struct Path: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Print the config file path.")

        mutating func run() {
            print(ConfigStore().fileURL.path)
        }
    }
}

private func pad(_ text: String, _ width: Int) -> String {
    if text.count >= width { return text + " " }
    return text + String(repeating: " ", count: width - text.count)
}
