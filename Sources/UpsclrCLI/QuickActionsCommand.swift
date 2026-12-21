import ArgumentParser
import Foundation
import UpsclrCore

struct QuickActionsCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "quick-actions",
        abstract: "Install, inspect, remove, or trigger native macOS Finder Quick Actions.",
        subcommands: [Install.self, Uninstall.self, Status.self, Trigger.self],
        defaultSubcommand: Status.self
    )

    struct Install: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Install 'Upscale with Upsclr' and 'Frame Gen with Upsclr' Finder Quick Actions."
        )

        @Option(name: .long, help: "Custom Services directory (default: ~/Library/Services).", completion: .directory)
        var dir: String?

        @Flag(name: .long, help: "Output as JSON.")
        var json: Bool = false

        mutating func run() throws {
            let customDir = dir.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) }
            let installed = try QuickActionManager.install(in: customDir)
            if json {
                try CLIJSON.printEncoded(QuickActionManager.allStatuses(in: customDir))
            } else {
                for url in installed {
                    print("Installed Finder Quick Action -> \(url.path)")
                }
            }
        }
    }

    struct Uninstall: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Remove Upsclr Finder Quick Actions from ~/Library/Services."
        )

        @Option(name: .long, help: "Custom Services directory (default: ~/Library/Services).", completion: .directory)
        var dir: String?

        @Flag(name: .long, help: "Output as JSON.")
        var json: Bool = false

        mutating func run() throws {
            struct ResultRow: Codable {
                let action: String
                let displayName: String
                let removed: Bool
            }
            let customDir = dir.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) }
            let removedMap = try QuickActionManager.uninstall(in: customDir)
            let rows = QuickActionKind.allCases.map { kind in
                ResultRow(action: kind.rawValue, displayName: kind.displayName, removed: removedMap[kind] ?? false)
            }
            if json {
                try CLIJSON.printEncoded(rows)
            } else {
                for row in rows {
                    print(row.removed ? "Removed \(row.displayName)." : "\(row.displayName) was not installed.")
                }
            }
        }
    }

    struct Status: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Check installation status of Upsclr Finder Quick Actions."
        )

        @Option(name: .long, help: "Custom Services directory (default: ~/Library/Services).", completion: .directory)
        var dir: String?

        @Flag(name: .long, help: "Output as JSON.")
        var json: Bool = false

        mutating func run() throws {
            let customDir = dir.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) }
            let statuses = QuickActionManager.allStatuses(in: customDir)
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
                    "installed (update available)"
                }
                print("\(s.displayName): \(state)  [\(s.path)]")
            }
        }
    }

    struct Trigger: ParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Hand off Finder-selected files to Upsclr.app as a Quick Action.",
            shouldDisplay: false
        )

        @Option(
            name: .long,
            help: "Quick Action mode: upscale or frame-gen.",
            completion: .list(QuickActionKind.allCases.map(\.rawValue))
        )
        var action: QuickActionKind = .upscale

        @Flag(name: .long, help: "Skip the Quick Sheet and run immediately with saved defaults.")
        var instant: Bool = false

        @Argument(help: "Input file paths from Finder.")
        var files: [String] = []

        mutating func run() throws {
            let expanded = files.map { ($0 as NSString).expandingTildeInPath }
            let validPaths = expanded.filter { path in
                let url = URL(fileURLWithPath: path)
                var isDir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else {
                    return false
                }
                if isDir.boolValue { return true }
                return action.accepts(url: url)
            }

            let targetPaths = validPaths.isEmpty ? expanded : validPaths
            guard !targetPaths.isEmpty else { return }

            let shouldRunInstant = instant || QuickActionManager.isOptionKeyHeld()
            let request = QuickActionRequest(
                action: action,
                filePaths: targetPaths,
                instant: shouldRunInstant
            )
            try QuickActionManager.saveRequest(request)

            let triggerURL = QuickActionManager.quickActionTriggerURL(requestID: request.id)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            if let appBundle = CLIInstaller.locateAppBundle() {
                process.arguments = ["-a", appBundle.path, triggerURL.absoluteString]
            } else {
                process.arguments = [triggerURL.absoluteString]
            }
            try process.run()
            process.waitUntilExit()
            if process.terminationStatus != 0 {
                throw ExitCode(process.terminationStatus)
            }
        }
    }
}
