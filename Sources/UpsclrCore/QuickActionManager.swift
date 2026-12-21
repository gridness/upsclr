import AppKit
import CoreGraphics
import Foundation

public enum QuickActionBehavior: String, Codable, CaseIterable, Sendable {
    case sheet
    case instant
    case app

    public var displayName: String {
        switch self {
        case .sheet: return "Quick Sheet (Option-click for instant)"
        case .instant: return "Run Immediately with Defaults"
        case .app: return "Open in Editor Window"
        }
    }
}

public enum QuickActionKind: String, CaseIterable, Codable, Sendable {
    case upscale = "upscale"
    case frameGen = "frame-gen"

    public var displayName: String {
        switch self {
        case .upscale: return "Upscale with Upsclr"
        case .frameGen: return "Frame Gen with Upsclr"
        }
    }

    public var shortLabel: String {
        switch self {
        case .upscale: return "Upscale"
        case .frameGen: return "Frame Gen"
        }
    }

    public var workflowFilename: String {
        "\(displayName).workflow"
    }

    public var bundleIdentifier: String {
        switch self {
        case .upscale: return "\(UpsclrInfo.bundleIdentifier).quickaction.upscale"
        case .frameGen: return "\(UpsclrInfo.bundleIdentifier).quickaction.framegen"
        }
    }

    public var sendFileTypes: [String] {
        switch self {
        case .upscale: return UpsclrInfo.allSupportedUTTypeIdentifiers
        case .frameGen: return UpsclrInfo.supportedVideoUTTypeIdentifiers
        }
    }

    public var serviceInputTypeIdentifier: String {
        switch self {
        case .upscale: return "com.apple.Automator.fileSystemObject"
        case .frameGen: return "com.apple.Automator.fileSystemObject.movie"
        }
    }

    public var iconName: String {
        switch self {
        case .upscale: return "UpscaleTemplate"
        case .frameGen: return "FrameGenTemplate"
        }
    }

    public var symbolName: String {
        switch self {
        case .upscale: return "wand.and.stars"
        case .frameGen: return "film.stack"
        }
    }

    public var subtitle: String {
        switch self {
        case .upscale: return "Images & videos (Preview pane & right-click)"
        case .frameGen: return "Videos only (Preview pane & right-click)"
        }
    }

    public func accepts(url: URL) -> Bool {
        switch self {
        case .upscale: return UpsclrInfo.isSupportedMediaURL(url)
        case .frameGen: return UpsclrInfo.isVideoURL(url)
        }
    }
}

public struct QuickActionRequest: Codable, Equatable, Sendable {
    public let id: String
    public let action: QuickActionKind
    public let filePaths: [String]
    public let instant: Bool
    public let createdAt: Date

    public init(
        id: String = UUID().uuidString,
        action: QuickActionKind,
        filePaths: [String],
        instant: Bool,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.action = action
        self.filePaths = filePaths
        self.instant = instant
        self.createdAt = createdAt
    }

    public var fileURLs: [URL] {
        filePaths.map { URL(fileURLWithPath: $0) }
    }
}

public struct QuickActionInstallStatus: Codable, Equatable, Sendable {
    public let action: String
    public let displayName: String
    public let path: String
    public let installed: Bool
    public let upToDate: Bool
}

public enum QuickActionManager {
    public static let urlScheme = "upsclr"
    public static let quickActionHost = "quick-action"
    private static let workflowFormatVersion = "2"

    public static func defaultServicesDirectory() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Services", isDirectory: true)
    }

    public static func defaultRequestDirectory() -> URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Caches/\(UpsclrInfo.bundleIdentifier)/quick-actions", isDirectory: true)
    }

    public static func workflowURL(for action: QuickActionKind, in directory: URL? = nil) -> URL {
        let dir = directory ?? defaultServicesDirectory()
        return dir.appendingPathComponent(action.workflowFilename, isDirectory: true)
    }

    public static func quickActionTriggerURL(requestID: String) -> URL {
        var components = URLComponents()
        components.scheme = urlScheme
        components.host = quickActionHost
        components.queryItems = [URLQueryItem(name: "id", value: requestID)]
        return components.url ?? URL(string: "\(urlScheme)://\(quickActionHost)?id=\(requestID)")!
    }

    public static func parseQuickActionRequestID(from url: URL) -> String? {
        guard url.scheme?.lowercased() == urlScheme,
              url.host?.lowercased() == quickActionHost,
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let id = components.queryItems?.first(where: { $0.name == "id" })?.value,
              !id.isEmpty,
              !id.contains("/"),
              !id.contains("..")
        else {
            return nil
        }
        return id
    }

    /// Reads the live hardware Option (Alt) key state so Quick Actions invoked from Finder
    /// capture Option-click reliably before Upsclr.app finishes launching.
    public static func isOptionKeyHeld() -> Bool {
        CGEventSource.flagsState(.combinedSessionState).contains(.maskAlternate)
    }

    // MARK: - Request Handoff Storage

    @discardableResult
    public static func saveRequest(
        _ request: QuickActionRequest,
        in directory: URL? = nil
    ) throws -> URL {
        let dir = directory ?? defaultRequestDirectory()
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        pruneStaleRequests(in: dir)

        let fileURL = dir.appendingPathComponent("\(request.id).json")
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(request)
        try data.write(to: fileURL, options: .atomic)
        return fileURL
    }

    public static func loadRequest(
        id: String,
        in directory: URL? = nil,
        consume: Bool = true
    ) -> QuickActionRequest? {
        guard !id.isEmpty, !id.contains("/"), !id.contains("..") else { return nil }
        let dir = directory ?? defaultRequestDirectory()
        let fileURL = dir.appendingPathComponent("\(id).json")
        guard let data = try? Data(contentsOf: fileURL) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try? decoder.decode(QuickActionRequest.self, from: data)
        if consume {
            try? FileManager.default.removeItem(at: fileURL)
        }
        return decoded
    }

    private static func pruneStaleRequests(in directory: URL) {
        let fm = FileManager.default
        let cutoff = Date().addingTimeInterval(-24 * 3600)
        guard let entries = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }
        for url in entries where url.pathExtension == "json" {
            if let values = try? url.resourceValues(forKeys: [.contentModificationDateKey]),
               let modified = values.contentModificationDate,
               modified < cutoff
            {
                try? fm.removeItem(at: url)
            }
        }
    }

    // MARK: - Collision-Safe Output Naming

    /// Computes a non-overwriting output file path in the same folder as `sourceURL`.
    /// Examples: `photo_upscaled.png`, `photo_upscaled 2.png`, `clip_60fps.mp4`.
    public static func uniqueOutputURL(
        for sourceURL: URL,
        suffix: String,
        fileExtension: String
    ) -> URL {
        let fm = FileManager.default
        let dir = sourceURL.deletingLastPathComponent()
        let base = sourceURL.deletingPathExtension().lastPathComponent
        let cleanExt = fileExtension.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let effectiveSuffix = suffix.isEmpty ? "_upscaled" : suffix

        let first = dir.appendingPathComponent("\(base)\(effectiveSuffix).\(cleanExt)")
        if !fm.fileExists(atPath: first.path) {
            return first
        }
        var counter = 2
        while counter < 10_000 {
            let candidate = dir.appendingPathComponent("\(base)\(effectiveSuffix) \(counter).\(cleanExt)")
            if !fm.fileExists(atPath: candidate.path) {
                return candidate
            }
            counter += 1
        }
        return dir.appendingPathComponent("\(base)\(effectiveSuffix)_\(UUID().uuidString.prefix(6)).\(cleanExt)")
    }

    public static func outputSuffixForVideo(
        baseSuffix: String,
        scale: Int,
        targetFPS: FrameRateTarget,
        sourceFPS: Double
    ) -> String {
        let hasFrameGen = targetFPS.requiresInterpolation(sourceFPS: sourceFPS)
        if scale == 1 && hasFrameGen {
            let resolved = Int(targetFPS.resolvedTargetFPS(sourceFPS: sourceFPS).rounded())
            return "_\(resolved)fps"
        }
        return baseSuffix.isEmpty ? "_upscaled" : baseSuffix
    }

    // MARK: - Install / Uninstall / Status

    @discardableResult
    public static func install(
        actions: [QuickActionKind] = QuickActionKind.allCases,
        in directory: URL? = nil,
        appBundleURL: URL? = nil,
        refreshServices: Bool = true
    ) throws -> [URL] {
        let fm = FileManager.default
        let dir = directory ?? defaultServicesDirectory()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)

        let preferredAppPath = (appBundleURL ?? CLIInstaller.locateAppBundle())?.standardizedFileURL.path
            ?? "/Applications/\(UpsclrInfo.appName).app"

        var installedURLs: [URL] = []
        for action in actions {
            let targetURL = workflowURL(for: action, in: dir)
            let stagingURL = dir.appendingPathComponent(".\(action.workflowFilename).tmp-\(UUID().uuidString)", isDirectory: true)
            defer { try? fm.removeItem(at: stagingURL) }

            let contentsDir = stagingURL.appendingPathComponent("Contents", isDirectory: true)
            let resourcesDir = contentsDir.appendingPathComponent("Resources", isDirectory: true)
            try fm.createDirectory(at: resourcesDir, withIntermediateDirectories: true)

            let infoData = try infoPlistData(for: action)
            try infoData.write(to: contentsDir.appendingPathComponent("Info.plist"), options: .atomic)

            let wflowData = try workflowDocumentData(for: action, preferredAppPath: preferredAppPath)
            try wflowData.write(to: contentsDir.appendingPathComponent("document.wflow"), options: .atomic)

            writeTemplateIcons(for: action, into: resourcesDir)

            let marker = stampValue(for: action, preferredAppPath: preferredAppPath)
            try marker.write(
                to: contentsDir.appendingPathComponent("upsclr-quickaction.stamp"),
                atomically: true,
                encoding: .utf8
            )

            if fm.fileExists(atPath: targetURL.path) {
                try fm.removeItem(at: targetURL)
            }
            try fm.moveItem(at: stagingURL, to: targetURL)
            installedURLs.append(targetURL)
        }

        if refreshServices {
            refreshSystemServices(appBundleURL: appBundleURL)
        }
        return installedURLs
    }

    @discardableResult
    public static func uninstall(
        actions: [QuickActionKind] = QuickActionKind.allCases,
        in directory: URL? = nil,
        refreshServices: Bool = true
    ) throws -> [QuickActionKind: Bool] {
        let fm = FileManager.default
        let dir = directory ?? defaultServicesDirectory()
        var results: [QuickActionKind: Bool] = [:]
        var removedAny = false
        for action in actions {
            let url = workflowURL(for: action, in: dir)
            if fm.fileExists(atPath: url.path) {
                try fm.removeItem(at: url)
                results[action] = true
                removedAny = true
            } else {
                results[action] = false
            }
        }
        if removedAny && refreshServices {
            refreshSystemServices()
        }
        return results
    }

    public static func status(
        for action: QuickActionKind,
        in directory: URL? = nil,
        appBundleURL: URL? = nil
    ) -> QuickActionInstallStatus {
        let fm = FileManager.default
        let url = workflowURL(for: action, in: directory)
        let infoURL = url.appendingPathComponent("Contents/Info.plist")
        let wflowURL = url.appendingPathComponent("Contents/document.wflow")
        guard fm.fileExists(atPath: infoURL.path), fm.fileExists(atPath: wflowURL.path) else {
            return QuickActionInstallStatus(
                action: action.rawValue,
                displayName: action.displayName,
                path: url.path,
                installed: false,
                upToDate: false
            )
        }
        let preferredAppPath = (appBundleURL ?? CLIInstaller.locateAppBundle())?.standardizedFileURL.path
            ?? "/Applications/\(UpsclrInfo.appName).app"
        let stampURL = url.appendingPathComponent("Contents/upsclr-quickaction.stamp")
        let existingStamp = try? String(contentsOf: stampURL, encoding: .utf8)
        let expectedStamp = stampValue(for: action, preferredAppPath: preferredAppPath)
        return QuickActionInstallStatus(
            action: action.rawValue,
            displayName: action.displayName,
            path: url.path,
            installed: true,
            upToDate: existingStamp == expectedStamp
        )
    }

    public static func allStatuses(
        in directory: URL? = nil,
        appBundleURL: URL? = nil
    ) -> [QuickActionInstallStatus] {
        QuickActionKind.allCases.map { status(for: $0, in: directory, appBundleURL: appBundleURL) }
    }

    public static func refreshSystemServices(appBundleURL: URL? = nil) {
        NSUpdateDynamicServices()
        let fm = FileManager.default

        if let appURL = appBundleURL ?? CLIInstaller.locateAppBundle() {
            let lsregisterPath = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
            if fm.isExecutableFile(atPath: lsregisterPath) {
                let reg = Process()
                reg.executableURL = URL(fileURLWithPath: lsregisterPath)
                reg.arguments = ["-f", appURL.path]
                reg.standardOutput = FileHandle.nullDevice
                reg.standardError = FileHandle.nullDevice
                try? reg.run()
                reg.waitUntilExit()
            }
        }

        let pbsPath = "/System/Library/CoreServices/pbs"
        guard fm.isExecutableFile(atPath: pbsPath) else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: pbsPath)
        process.arguments = ["-flush"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
        process.waitUntilExit()
    }

    // MARK: - Bundle Generation Internals

    private static func stampValue(for action: QuickActionKind, preferredAppPath: String) -> String {
        "\(workflowFormatVersion)|\(UpsclrInfo.version)|\(action.rawValue)|\(preferredAppPath)\n"
    }

    private static func infoPlistData(for action: QuickActionKind) throws -> Data {
        let plist: [String: Any] = [
            "CFBundleDevelopmentRegion": "en",
            "CFBundleIdentifier": action.bundleIdentifier,
            "CFBundleInfoDictionaryVersion": "6.0",
            "CFBundleName": action.displayName,
            "CFBundlePackageType": "BNDL",
            "CFBundleShortVersionString": UpsclrInfo.version,
            "CFBundleVersion": UpsclrInfo.version,
            "NSServices": [
                [
                    "NSBackgroundColorName": "background",
                    "NSIconName": action.iconName,
                    "NSMenuItem": [
                        "default": action.displayName,
                    ],
                    "NSMessage": "runWorkflowAsService",
                    "NSRequiredContext": [
                        "NSApplicationIdentifier": "com.apple.finder",
                    ],
                    "NSSendFileTypes": action.sendFileTypes,
                ],
            ],
        ]
        return try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
    }

    private static func shellCommandScript(for action: QuickActionKind, preferredAppPath: String) -> String {
        let escapedApp = preferredAppPath
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "$", with: "\\$")
            .replacingOccurrences(of: "`", with: "\\`")

        return """
        #!/bin/zsh
        set -u
        ACTION="\(action.rawValue)"
        PREFERRED_APP="\(escapedApp)"

        find_cli() {
          for candidate in \\
            "$PREFERRED_APP/Contents/MacOS/upsclr" \\
            "/Applications/Upsclr.app/Contents/MacOS/upsclr" \\
            "$HOME/Applications/Upsclr.app/Contents/MacOS/upsclr" \\
            "$HOME/.local/bin/upsclr"
          do
            if [[ -n "$candidate" && -x "$candidate" ]]; then
              printf '%s\\n' "$candidate"
              return 0
            fi
          done
          local found_app
          found_app="$(/usr/bin/mdfind "kMDItemCFBundleIdentifier == '\(UpsclrInfo.bundleIdentifier)'" 2>/dev/null | /usr/bin/head -n 1 || true)"
          if [[ -n "$found_app" && -x "$found_app/Contents/MacOS/upsclr" ]]; then
            printf '%s\\n' "$found_app/Contents/MacOS/upsclr"
            return 0
          fi
          return 1
        }

        CLI="$(find_cli || true)"
        if [[ -n "$CLI" ]]; then
          exec "$CLI" quick-actions trigger --action "$ACTION" -- "$@"
        else
          /usr/bin/open -b \(UpsclrInfo.bundleIdentifier) "$@"
        fi
        """
    }

    private static func workflowDocumentData(for action: QuickActionKind, preferredAppPath: String) throws -> Data {
        let inputUUID: String
        let outputUUID: String
        let actionUUID: String
        switch action {
        case .upscale:
            inputUUID = "A19E67E5-4E6B-4C71-9E12-8C62E22D1001"
            outputUUID = "A19E67E5-4E6B-4C71-9E12-8C62E22D1002"
            actionUUID = "A19E67E5-4E6B-4C71-9E12-8C62E22D1003"
        case .frameGen:
            inputUUID = "B29E67E5-4E6B-4C71-9E12-8C62E22D2001"
            outputUUID = "B29E67E5-4E6B-4C71-9E12-8C62E22D2002"
            actionUUID = "B29E67E5-4E6B-4C71-9E12-8C62E22D2003"
        }

        let command = shellCommandScript(for: action, preferredAppPath: preferredAppPath)

        let doc: [String: Any] = [
            "AMApplicationBuild": "526",
            "AMApplicationVersion": "2.10",
            "AMDocumentVersion": "2",
            "actions": [
                [
                    "action": [
                        "AMAccepts": [
                            "Container": "List",
                            "Optional": true,
                            "Types": ["com.apple.cocoa.path"],
                        ],
                        "AMActionVersion": "2.0.3",
                        "AMApplication": ["Automator"],
                        "AMParameterProperties": [
                            "COMMAND_STRING": [String: Any](),
                            "CheckedForUserDefaultShell": [String: Any](),
                            "inputMethod": [String: Any](),
                            "shell": [String: Any](),
                            "source": [String: Any](),
                        ],
                        "AMProvides": [
                            "Container": "List",
                            "Types": ["com.apple.cocoa.path"],
                        ],
                        "ActionBundlePath": "/System/Library/Automator/Run Shell Script.action",
                        "ActionName": "Run Shell Script",
                        "ActionParameters": [
                            "COMMAND_STRING": command,
                            "CheckedForUserDefaultShell": true,
                            "inputMethod": 1,
                            "shell": "/bin/zsh",
                            "source": "",
                        ],
                        "BundleIdentifier": "com.apple.RunShellScript",
                        "CFBundleVersion": "2.0.3",
                        "CanShowSelectedItemsWhenRun": false,
                        "CanShowWhenRun": false,
                        "Category": ["AMCategoryUtilities"],
                        "Class Name": "RunShellScriptAction",
                        "InputUUID": inputUUID,
                        "Keywords": ["Shell", "Script", "Command", "Run", "Unix"],
                        "OutputUUID": outputUUID,
                        "UUID": actionUUID,
                        "UnlocalizedApplications": ["Automator"],
                        "arguments": [
                            "0": [
                                "default value": 1,
                                "name": "inputMethod",
                                "required": "0",
                                "type": "0",
                                "uuid": "0",
                            ],
                            "1": [
                                "default value": false,
                                "name": "CheckedForUserDefaultShell",
                                "required": "0",
                                "type": "0",
                                "uuid": "1",
                            ],
                            "2": [
                                "default value": "",
                                "name": "source",
                                "required": "0",
                                "type": "0",
                                "uuid": "2",
                            ],
                            "3": [
                                "default value": "",
                                "name": "COMMAND_STRING",
                                "required": "0",
                                "type": "0",
                                "uuid": "3",
                            ],
                            "4": [
                                "default value": "/bin/zsh",
                                "name": "shell",
                                "required": "0",
                                "type": "0",
                                "uuid": "4",
                            ],
                        ],
                        "isViewVisible": 1,
                    ],
                    "isViewVisible": 1,
                ],
            ],
            "connectors": [String: Any](),
            "workflowMetaData": [
                "applicationBundleID": "com.apple.finder",
                "applicationBundleIDsByPath": [
                    "/System/Library/CoreServices/Finder.app": "com.apple.finder",
                ],
                "applicationPath": "/System/Library/CoreServices/Finder.app",
                "applicationPaths": [
                    "/System/Library/CoreServices/Finder.app",
                ],
                "backgroundColorName": "blackColor",
                "inputTypeIdentifier": action.serviceInputTypeIdentifier,
                "outputTypeIdentifier": "com.apple.Automator.nothing",
                "presentationMode": 15,
                "processesInput": 0,
                "serviceApplicationBundleID": "com.apple.finder",
                "serviceApplicationPath": "/System/Library/CoreServices/Finder.app",
                "serviceInputTypeIdentifier": action.serviceInputTypeIdentifier,
                "serviceOutputTypeIdentifier": "com.apple.Automator.nothing",
                "serviceProcessesInput": 0,
                "systemImageName": "NSActionTemplate",
                "useAutomaticInputType": 0,
                "workflowTypeIdentifier": "com.apple.Automator.servicesMenu",
            ],
        ]

        return try PropertyListSerialization.data(fromPropertyList: doc, format: .xml, options: 0)
    }

    private static func writeTemplateIcons(for action: QuickActionKind, into resourcesDir: URL) {
        let baseName = action.iconName
        if let png1x = renderSymbolPNG(symbolName: action.symbolName, pixelSize: 24) {
            try? png1x.write(to: resourcesDir.appendingPathComponent("\(baseName).png"), options: .atomic)
        }
        if let png2x = renderSymbolPNG(symbolName: action.symbolName, pixelSize: 48) {
            try? png2x.write(to: resourcesDir.appendingPathComponent("\(baseName)@2x.png"), options: .atomic)
        }
    }

    private static func renderSymbolPNG(symbolName: String, pixelSize: Int) -> Data? {
        let config = NSImage.SymbolConfiguration(pointSize: CGFloat(pixelSize) * 0.72, weight: .medium)
        guard let symbol = NSImage(systemSymbolName: symbolName, accessibilityDescription: nil)?
            .withSymbolConfiguration(config)
        else {
            return nil
        }

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelSize,
            pixelsHigh: pixelSize,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return nil
        }

        rep.size = NSSize(width: pixelSize, height: pixelSize)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.current = ctx
        ctx.imageInterpolation = .high

        let srcSize = symbol.size
        guard srcSize.width > 0, srcSize.height > 0 else { return nil }
        let maxSide = CGFloat(pixelSize) * 0.84
        let scale = min(maxSide / srcSize.width, maxSide / srcSize.height)
        let drawW = srcSize.width * scale
        let drawH = srcSize.height * scale
        let drawRect = NSRect(
            x: (CGFloat(pixelSize) - drawW) * 0.5,
            y: (CGFloat(pixelSize) - drawH) * 0.5,
            width: drawW,
            height: drawH
        )
        symbol.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0)
        return rep.representation(using: .png, properties: [:])
    }
}
