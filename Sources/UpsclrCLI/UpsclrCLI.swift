import ArgumentParser
import Foundation
import UpsclrCore

extension UpscalePreset: ExpressibleByArgument {}
extension OutputFormat: ExpressibleByArgument {}
extension ComputePreference: ExpressibleByArgument {}
extension ConfigKey: ExpressibleByArgument {}
extension ShellKind: ExpressibleByArgument {}

enum SkillTargetOption: String, ExpressibleByArgument, CaseIterable {
    case agents
    case claude
    case codex
    case all

    var targets: [SkillTarget] {
        switch self {
        case .agents: return [.agents]
        case .claude: return [.claude]
        case .codex: return [.codex]
        case .all: return SkillTarget.allCases
        }
    }
}

enum ShellOption: String, ExpressibleByArgument, CaseIterable {
    case auto
    case zsh
    case bash
    case fish

    var resolved: ShellKind {
        switch self {
        case .auto: return ShellKind.detectCurrent()
        case .zsh: return .zsh
        case .bash: return .bash
        case .fish: return .fish
        }
    }
}

enum CLIJSON {
    static func printEncoded<T: Encodable>(_ value: T) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(value)
        if let str = String(data: data, encoding: .utf8) {
            print(str)
        }
    }
}

enum DynamicCompletions {
    @Sendable
    static func modelIDs(_ args: [String], _ index: Int, _ prefix: String) -> [String] {
        let config = ConfigStore().load()
        let customDir = config.customModelsDir.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let registry = ModelRegistry(customModelsDirectory: customDir)
        let ids = registry.listModels().map(\.id)
        let defaults = ["universal-2x", "universal-4x", "photo-4x", "art-2x", "art-4x"]
        let pool = ids.isEmpty ? defaults : ids
        return pool.filter { prefix.isEmpty || $0.hasPrefix(prefix) }
    }

    @Sendable
    static func configValues(_ args: [String], _ index: Int, _ prefix: String) -> [String] {
        guard index > 0, let key = ConfigKey(rawValue: args[index - 1]) else {
            return []
        }
        let candidates: [String]
        switch key {
        case .preset: candidates = UpscalePreset.allCases.map(\.rawValue)
        case .scale: candidates = ["2", "4"]
        case .format: candidates = OutputFormat.allCases.map(\.rawValue)
        case .quality: candidates = ["0.85", "0.90", "0.92", "0.95", "1.0"]
        case .tileSize: candidates = ["auto", "256", "512"]
        case .tileOverlap: candidates = ["16", "24", "32"]
        case .compute: candidates = ComputePreference.allCases.map(\.rawValue)
        case .suffix: candidates = ["_upscaled", "_2x", "_4x"]
        case .preserveMetadata: candidates = ["true", "false"]
        case .customModelsDir: candidates = []
        }
        return candidates.filter { prefix.isEmpty || $0.hasPrefix(prefix) }
    }
}

@main
struct UpsclrCLI: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: UpsclrInfo.cliName,
        abstract: "Offline Apple Silicon Core ML image upscaler.",
        discussion: """
        Upscale photos, illustrations, anime, and folders of images locally on your Mac.
        Shares models and configuration (~/.config/upsclr/config.json) with Upsclr.app.
        """,
        version: UpsclrInfo.version,
        subcommands: [
            UpscaleCommand.self,
            ModelsCommand.self,
            ConfigCommand.self,
            SkillCommand.self,
            CompletionsCommand.self,
            InfoCommand.self,
            InstallCLICommand.self,
            GUICommand.self,
        ],
        defaultSubcommand: UpscaleCommand.self
    )
}
