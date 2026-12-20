import Foundation

public enum ShellKind: String, CaseIterable, Codable, Sendable {
    case zsh
    case bash
    case fish

    public static func detectCurrent() -> ShellKind {
        let shellEnv = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        let name = URL(fileURLWithPath: shellEnv).lastPathComponent.lowercased()
        if name.contains("fish") { return .fish }
        if name.contains("bash") { return .bash }
        return .zsh
    }

    public var completionFilename: String {
        switch self {
        case .zsh: return "_\(UpsclrInfo.cliName)"
        case .bash: return "\(UpsclrInfo.cliName)"
        case .fish: return "\(UpsclrInfo.cliName).fish"
        }
    }

    public func defaultCompletionDirectory() -> URL {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        switch self {
        case .zsh:
            let homebrewSiteFunctions = URL(fileURLWithPath: "/opt/homebrew/share/zsh/site-functions", isDirectory: true)
            if fm.isWritableFile(atPath: homebrewSiteFunctions.path) {
                return homebrewSiteFunctions
            }
            let usrLocalSiteFunctions = URL(fileURLWithPath: "/usr/local/share/zsh/site-functions", isDirectory: true)
            if fm.isWritableFile(atPath: usrLocalSiteFunctions.path) {
                return usrLocalSiteFunctions
            }
            return home.appendingPathComponent(".zsh/completions", isDirectory: true)
        case .bash:
            return home.appendingPathComponent(".local/share/bash-completion/completions", isDirectory: true)
        case .fish:
            return home.appendingPathComponent(".config/fish/completions", isDirectory: true)
        }
    }

    public func defaultCompletionFileURL() -> URL {
        defaultCompletionDirectory().appendingPathComponent(completionFilename)
    }

    public func activationHint(installedPath: String) -> String {
        let dir = URL(fileURLWithPath: installedPath).deletingLastPathComponent().path
        switch self {
        case .zsh:
            if dir == "/opt/homebrew/share/zsh/site-functions" || dir == "/usr/local/share/zsh/site-functions" {
                return "Restart your shell or run: autoload -Uz compinit && compinit"
            }
            return "Ensure fpath=(\(dir) $fpath) is before compinit in ~/.zshrc, then restart your shell."
        case .bash:
            return "Source \(installedPath) in ~/.bashrc or restart bash with bash-completion enabled."
        case .fish:
            return "Fish loads completions automatically on next shell start."
        }
    }
}

public struct CLIInstallStatus: Codable, Sendable {
    public let embeddedBinaryPath: String?
    public let linkPath: String
    public let installed: Bool
    public let pointsToEmbedded: Bool
}

public struct CompletionInstallStatus: Codable, Sendable {
    public let shell: String
    public let path: String
    public let installed: Bool
}

public enum CLIInstaller {
    public static func defaultBinDirectory() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/bin", isDirectory: true)
    }

    public static func locateEmbeddedCLI() -> URL? {
        let fm = FileManager.default
        if let execURL = Bundle.main.executableURL?.resolvingSymlinksInPath() {
            if execURL.lastPathComponent == UpsclrInfo.cliName {
                return execURL
            }
            let sibling = execURL.deletingLastPathComponent().appendingPathComponent(UpsclrInfo.cliName)
            if fm.isExecutableFile(atPath: sibling.path) {
                return sibling
            }
        }
        let appCandidate = URL(fileURLWithPath: "/Applications/\(UpsclrInfo.appName).app/Contents/MacOS/\(UpsclrInfo.cliName)")
        if fm.isExecutableFile(atPath: appCandidate.path) {
            return appCandidate
        }
        return nil
    }

    public static func locateAppBundle() -> URL? {
        let fm = FileManager.default
        if let execURL = Bundle.main.executableURL?.resolvingSymlinksInPath() {
            // Check if inside *.app/Contents/MacOS/*
            let macOSDir = execURL.deletingLastPathComponent()
            let contentsDir = macOSDir.deletingLastPathComponent()
            let appDir = contentsDir.deletingLastPathComponent()
            if appDir.pathExtension == "app" && fm.fileExists(atPath: appDir.path) {
                return appDir
            }
            // Check dist/Upsclr.app relative to repo build dir
            var cursor = macOSDir
            for _ in 0..<5 {
                let distApp = cursor.appendingPathComponent("dist/\(UpsclrInfo.appName).app")
                if fm.fileExists(atPath: distApp.path) {
                    return distApp
                }
                cursor = cursor.deletingLastPathComponent()
            }
        }
        let installedApp = URL(fileURLWithPath: "/Applications/\(UpsclrInfo.appName).app")
        if fm.fileExists(atPath: installedApp.path) {
            return installedApp
        }
        return nil
    }

    public static func cliStatus(binDirectory: URL? = nil) -> CLIInstallStatus {
        let fm = FileManager.default
        let dir = binDirectory ?? defaultBinDirectory()
        let linkURL = dir.appendingPathComponent(UpsclrInfo.cliName)
        let embedded = locateEmbeddedCLI()
        let exists = fm.fileExists(atPath: linkURL.path)
        let resolved = exists ? linkURL.resolvingSymlinksInPath().standardizedFileURL.path : nil
        let points = (embedded != nil && resolved == embedded?.standardizedFileURL.path)
        return CLIInstallStatus(
            embeddedBinaryPath: embedded?.path,
            linkPath: linkURL.path,
            installed: exists,
            pointsToEmbedded: points
        )
    }

    public static func installCLI(binDirectory: URL? = nil, force: Bool = false) throws -> URL {
        guard let embedded = locateEmbeddedCLI() else {
            throw UpsclrError.coreMLError("Could not locate the '\(UpsclrInfo.cliName)' executable to link.")
        }
        let fm = FileManager.default
        let dir = binDirectory ?? defaultBinDirectory()
        let linkURL = dir.appendingPathComponent(UpsclrInfo.cliName)

        try fm.createDirectory(at: dir, withIntermediateDirectories: true)

        if fm.fileExists(atPath: linkURL.path) || (try? fm.attributesOfItem(atPath: linkURL.path)) != nil {
            let resolved = linkURL.resolvingSymlinksInPath().standardizedFileURL
            if resolved == embedded.standardizedFileURL {
                return linkURL
            }
            if !force {
                throw UpsclrError.fileAlreadyExists(linkURL)
            }
            try fm.removeItem(at: linkURL)
        }

        try fm.createSymbolicLink(at: linkURL, withDestinationURL: embedded)
        return linkURL
    }

    public static func installCompletionScript(
        _ script: String,
        shell: ShellKind,
        directory: URL? = nil
    ) throws -> URL {
        let fm = FileManager.default
        let dir = directory ?? shell.defaultCompletionDirectory()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let fileURL = dir.appendingPathComponent(shell.completionFilename)
        try script.write(to: fileURL, atomically: true, encoding: .utf8)
        return fileURL
    }

    public static func completionStatuses() -> [CompletionInstallStatus] {
        let fm = FileManager.default
        return ShellKind.allCases.map { shell in
            let url = shell.defaultCompletionFileURL()
            return CompletionInstallStatus(
                shell: shell.rawValue,
                path: url.path,
                installed: fm.fileExists(atPath: url.path)
            )
        }
    }

    public static func hardwareSummary() -> String {
        var size: size_t = 0
        sysctlbyname("machdep.cpu.brand_string", nil, &size, nil, 0)
        var buffer = [CChar](repeating: 0, count: max(1, size))
        if size > 0, sysctlbyname("machdep.cpu.brand_string", &buffer, &size, nil, 0) == 0 {
            return String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        }
        return "Apple Silicon"
    }
}
