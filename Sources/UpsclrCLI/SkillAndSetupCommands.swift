import ArgumentParser
import Foundation
import UpsclrCore

struct SkillCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "skill",
        abstract: "Install, inspect, or print the agent SKILL.md for Upsclr.",
        subcommands: [Install.self, Uninstall.self, Status.self, Print.self],
        defaultSubcommand: Status.self
    )

    struct InstallResult: Codable {
        let target: String
        let path: String
    }

    struct Install: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Install the upsclr agent skill so AI agents can call and configure Upsclr."
        )

        @Option(
            name: [.short, .long],
            help: "Install target: agents (~/.agents/skills), claude, codex, or all.",
            completion: .list(SkillTargetOption.allCases.map(\.rawValue))
        )
        var target: SkillTargetOption = .agents

        @Option(name: .long, help: "Custom skill directory (writes <dir>/SKILL.md).", completion: .directory)
        var dir: String?

        @Flag(name: [.short, .long], help: "Overwrite an existing modified SKILL.md.")
        var force: Bool = false

        @Flag(name: .long, help: "Output as JSON.")
        var json: Bool = false

        mutating func run() throws {
            var installed: [InstallResult] = []
            if let dir {
                let url = URL(fileURLWithPath: (dir as NSString).expandingTildeInPath, isDirectory: true)
                let written = try SkillManager.install(toDirectory: url, force: force)
                installed.append(InstallResult(target: "custom", path: written.path))
            } else {
                for t in target.targets {
                    let written = try SkillManager.install(to: t, force: force)
                    installed.append(InstallResult(target: t.rawValue, path: written.path))
                }
            }

            if json {
                try CLIJSON.printEncoded(installed)
            } else {
                for item in installed {
                    print("Installed upsclr skill (\(item.target)) -> \(item.path)")
                }
            }
        }
    }

    struct Uninstall: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Remove the installed upsclr agent skill.")

        @Option(
            name: [.short, .long],
            help: "Target to remove: agents, claude, codex, or all.",
            completion: .list(SkillTargetOption.allCases.map(\.rawValue))
        )
        var target: SkillTargetOption = .agents

        @Option(name: .long, help: "Custom skill directory to uninstall from.", completion: .directory)
        var dir: String?

        @Flag(name: .long, help: "Output as JSON.")
        var json: Bool = false

        mutating func run() throws {
            struct UninstallResult: Codable {
                let target: String
                let removed: Bool
            }
            var results: [UninstallResult] = []
            if let dir {
                let url = URL(fileURLWithPath: (dir as NSString).expandingTildeInPath, isDirectory: true)
                let removed = try SkillManager.uninstall(fromDirectory: url)
                results.append(UninstallResult(target: url.path, removed: removed))
            } else {
                for t in target.targets {
                    let removed = try SkillManager.uninstall(from: t)
                    results.append(UninstallResult(target: t.rawValue, removed: removed))
                }
            }

            if json {
                try CLIJSON.printEncoded(results)
            } else {
                for item in results {
                    print(item.removed ? "Removed skill from \(item.target)." : "No skill installed at \(item.target).")
                }
            }
        }
    }

    struct Status: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Check where the upsclr agent skill is installed.")

        @Option(name: .long, help: "Check a custom skill directory.", completion: .directory)
        var dir: String?

        @Flag(name: .long, help: "Output as JSON.")
        var json: Bool = false

        mutating func run() throws {
            let statuses: [SkillInstallStatus]
            if let dir {
                let url = URL(fileURLWithPath: (dir as NSString).expandingTildeInPath, isDirectory: true)
                statuses = [SkillManager.status(name: "custom", directoryURL: url)]
            } else {
                statuses = SkillManager.allStatuses()
            }

            if json {
                try CLIJSON.printEncoded(statuses)
                return
            }

            for s in statuses {
                let state = if !s.installed {
                    "not installed"
                } else if s.upToDate {
                    "installed (v\(UpsclrInfo.version))"
                } else {
                    "installed (outdated/modified)"
                }
                print("\(s.target): \(state)  [\(s.path)]")
            }
        }
    }

    struct Print: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Print the bundled SKILL.md to stdout.")

        mutating func run() {
            Swift.print(SkillManager.canonicalSkillMarkdown(), terminator: "")
        }
    }
}

struct CompletionsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "completions",
        abstract: "Generate or install shell autocompletion scripts (zsh, bash, fish).",
        subcommands: [Print.self, Install.self, Status.self],
        defaultSubcommand: Status.self
    )

    static func generateScript(for shell: ShellKind) -> String {
        let parserShell: CompletionShell
        switch shell {
        case .zsh: parserShell = .zsh
        case .bash: parserShell = .bash
        case .fish: parserShell = .fish
        }
        return UpsclrCLI.completionScript(for: parserShell)
    }

    struct Print: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Print a completion script to stdout.")

        @Argument(
            help: "Shell: auto, zsh, bash, or fish.",
            completion: .list(ShellOption.allCases.map(\.rawValue))
        )
        var shell: ShellOption = .auto

        mutating func run() {
            Swift.print(CompletionsCommand.generateScript(for: shell.resolved))
        }
    }

    struct Install: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Install shell completions for upsclr.")

        @Option(
            name: [.short, .long],
            help: "Target shell: auto, zsh, bash, or fish.",
            completion: .list(ShellOption.allCases.map(\.rawValue))
        )
        var shell: ShellOption = .auto

        @Option(name: .long, help: "Custom directory for the completion file.", completion: .directory)
        var dir: String?

        @Flag(name: .long, help: "Output as JSON.")
        var json: Bool = false

        mutating func run() throws {
            let resolvedShell = shell.resolved
            let script = CompletionsCommand.generateScript(for: resolvedShell)
            let customDir = dir.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) }
            let installedURL = try CLIInstaller.installCompletionScript(script, shell: resolvedShell, directory: customDir)
            let hint = resolvedShell.activationHint(installedPath: installedURL.path)

            if json {
                struct Payload: Codable {
                    let shell: String
                    let path: String
                    let hint: String
                }
                try CLIJSON.printEncoded(Payload(shell: resolvedShell.rawValue, path: installedURL.path, hint: hint))
            } else {
                print("Installed \(resolvedShell.rawValue) completions -> \(installedURL.path)")
                print(hint)
            }
        }
    }

    struct Status: ParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Show shell completion installation status.")

        @Flag(name: .long, help: "Output as JSON.")
        var json: Bool = false

        mutating func run() throws {
            let statuses = CLIInstaller.completionStatuses()
            if json {
                try CLIJSON.printEncoded(statuses)
                return
            }
            for s in statuses {
                print("\(s.shell): \(s.installed ? "installed" : "not installed")  [\(s.path)]")
            }
        }
    }
}

struct InfoCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "info",
        abstract: "Show Upsclr version, hardware, models, CLI, completions, and skill status."
    )

    @Flag(name: .long, help: "Output as JSON.")
    var json: Bool = false

    struct Payload: Codable {
        let version: String
        let hardware: String
        let configPath: String
        let appBundlePath: String?
        let modelCount: Int
        let modelIDs: [String]
        let video: VideoCapabilitiesStatus
        let cli: CLIInstallStatus
        let skills: [SkillInstallStatus]
        let completions: [CompletionInstallStatus]
        let quickActions: [QuickActionInstallStatus]
    }

    mutating func run() throws {
        let store = ConfigStore()
        let config = store.load()
        let customDir = config.customModelsDir.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let models = ModelRegistry(customModelsDirectory: customDir).listModels()
        let videoCaps = VideoCapabilities.status()

        let payload = Payload(
            version: UpsclrInfo.version,
            hardware: CLIInstaller.hardwareSummary(),
            configPath: store.fileURL.path,
            appBundlePath: CLIInstaller.locateAppBundle()?.path,
            modelCount: models.count,
            modelIDs: models.map(\.id),
            video: videoCaps,
            cli: CLIInstaller.cliStatus(),
            skills: SkillManager.allStatuses(),
            completions: CLIInstaller.completionStatuses(),
            quickActions: QuickActionManager.allStatuses()
        )

        if json {
            try CLIJSON.printEncoded(payload)
            return
        }

        print("Upsclr v\(payload.version)")
        print("Hardware:    \(payload.hardware)")
        print("App bundle:  \(payload.appBundlePath ?? "not found")")
        print("Config:      \(payload.configPath)")
        print("Models (\(payload.modelCount)):  \(payload.modelIDs.joined(separator: ", "))")
        print("Video SR:    Apple Temporal SR (\(videoCaps.appleSuperResolutionModelState.displayName)), Core ML (Ready)")
        print("Frame Gen:   VideoToolbox FRC (\(videoCaps.frameRateConversionSupported ? "Ready, up to 8K" : "Unsupported"))")
        print("CLI link:    \(payload.cli.installed ? payload.cli.linkPath : "not linked (\(payload.cli.linkPath))")")
        let installedQA = payload.quickActions.filter(\.installed).map(\.displayName)
        print("Finder QA:   \(installedQA.isEmpty ? "none installed (run: upsclr quick-actions install)" : installedQA.joined(separator: ", "))")
        let installedSkills = payload.skills.filter(\.installed).map(\.target)
        print("Skills:      \(installedSkills.isEmpty ? "none installed (run: upsclr skill install)" : installedSkills.joined(separator: ", "))")
        let installedComp = payload.completions.filter(\.installed).map(\.shell)
        print("Completions: \(installedComp.isEmpty ? "none installed (run: upsclr completions install)" : installedComp.joined(separator: ", "))")
    }
}

struct InstallCLICommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "install-cli",
        abstract: "Symlink the embedded upsclr CLI onto PATH (~/.local/bin/upsclr by default)."
    )

    @Option(name: .long, help: "Target bin directory (default: ~/.local/bin).", completion: .directory)
    var dir: String?

    @Flag(name: [.short, .long], help: "Replace an existing symlink or file.")
    var force: Bool = false

    @Flag(name: .long, help: "Output as JSON.")
    var json: Bool = false

    mutating func run() throws {
        let binDir = dir.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) }
        let linked = try CLIInstaller.installCLI(binDirectory: binDir, force: force)
        if json {
            try CLIJSON.printEncoded(["linkPath": linked.path])
        } else {
            print("Linked upsclr CLI -> \(linked.path)")
        }
    }
}

struct GUICommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "gui",
        abstract: "Open the Upsclr macOS app, optionally with image or video files."
    )

    @Argument(
        help: "Optional image or video files to open in Upsclr.app.",
        completion: .file(extensions: Array(UpsclrInfo.allSupportedExtensions).sorted())
    )
    var files: [String] = []

    mutating func run() throws {
        guard let appURL = CLIInstaller.locateAppBundle() else {
            throw ValidationError("Could not locate Upsclr.app. Build it with 'just bundle' or install it in /Applications.")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        var args = ["-a", appURL.path]
        args.append(contentsOf: files.map { ($0 as NSString).expandingTildeInPath })
        process.arguments = args
        try process.run()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            throw ExitCode(process.terminationStatus)
        }
    }
}
