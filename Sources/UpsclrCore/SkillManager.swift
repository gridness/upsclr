import Foundation

public enum SkillTarget: String, CaseIterable, Codable, Sendable {
    case agents
    case claude
    case codex

    public var displayName: String {
        switch self {
        case .agents: return "Agents (~/.agents/skills/upsclr)"
        case .claude: return "Claude Code (~/.claude/skills/upsclr)"
        case .codex: return "Codex (~/.codex/skills/upsclr)"
        }
    }

    public var directoryURL: URL {
        let home = FileManager.default.homeDirectoryForCurrentUser
        switch self {
        case .agents:
            return home.appendingPathComponent(".agents/skills/upsclr", isDirectory: true)
        case .claude:
            return home.appendingPathComponent(".claude/skills/upsclr", isDirectory: true)
        case .codex:
            return home.appendingPathComponent(".codex/skills/upsclr", isDirectory: true)
        }
    }

    public var skillFileURL: URL {
        directoryURL.appendingPathComponent("SKILL.md")
    }
}

public struct SkillInstallStatus: Codable, Sendable {
    public let target: String
    public let path: String
    public let installed: Bool
    public let upToDate: Bool
}

public enum SkillManager {
    public static func canonicalSkillMarkdown() -> String {
        for url in skillResourceSearchPaths() {
            if let text = try? String(contentsOf: url, encoding: .utf8), !text.isEmpty {
                return text
            }
        }
        return embeddedFallbackSkill
    }

    private static func skillResourceSearchPaths() -> [URL] {
        var paths: [URL] = []
        if let res = Bundle.main.resourceURL {
            paths.append(res.appendingPathComponent("Skill/SKILL.md"))
        }
        if let execPath = Bundle.main.executableURL?.resolvingSymlinksInPath() {
            let macOSDir = execPath.deletingLastPathComponent()
            let contentsDir = macOSDir.deletingLastPathComponent()
            paths.append(contentsDir.appendingPathComponent("Resources/Skill/SKILL.md"))

            var cursor = macOSDir
            for _ in 0..<5 {
                paths.append(cursor.appendingPathComponent("Resources/Skill/SKILL.md"))
                cursor = cursor.deletingLastPathComponent()
            }
        }
        let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        paths.append(cwd.appendingPathComponent("Resources/Skill/SKILL.md"))
        return paths
    }

    public static func install(to target: SkillTarget, force: Bool = false) throws -> URL {
        try install(toDirectory: target.directoryURL, force: force)
    }

    public static func install(toDirectory directoryURL: URL, force: Bool = false) throws -> URL {
        let fm = FileManager.default
        let skillURL = directoryURL.appendingPathComponent("SKILL.md")
        let content = canonicalSkillMarkdown()

        if fm.fileExists(atPath: skillURL.path) && !force {
            if let existing = try? String(contentsOf: skillURL, encoding: .utf8), existing == content {
                return skillURL
            }
            throw UpsclrError.fileAlreadyExists(skillURL)
        }

        try fm.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        try content.write(to: skillURL, atomically: true, encoding: .utf8)
        return skillURL
    }

    @discardableResult
    public static func uninstall(from target: SkillTarget) throws -> Bool {
        try uninstall(fromDirectory: target.directoryURL)
    }

    @discardableResult
    public static func uninstall(fromDirectory directoryURL: URL) throws -> Bool {
        let fm = FileManager.default
        let skillURL = directoryURL.appendingPathComponent("SKILL.md")
        guard fm.fileExists(atPath: skillURL.path) else {
            return false
        }
        try fm.removeItem(at: skillURL)
        if let remaining = try? fm.contentsOfDirectory(atPath: directoryURL.path), remaining.isEmpty {
            try? fm.removeItem(at: directoryURL)
        }
        return true
    }

    public static func status(for target: SkillTarget) -> SkillInstallStatus {
        status(name: target.rawValue, directoryURL: target.directoryURL)
    }

    public static func status(name: String, directoryURL: URL) -> SkillInstallStatus {
        let skillURL = directoryURL.appendingPathComponent("SKILL.md")
        let fm = FileManager.default
        guard fm.fileExists(atPath: skillURL.path),
              let existing = try? String(contentsOf: skillURL, encoding: .utf8)
        else {
            return SkillInstallStatus(target: name, path: skillURL.path, installed: false, upToDate: false)
        }
        let canonical = canonicalSkillMarkdown()
        return SkillInstallStatus(
            target: name,
            path: skillURL.path,
            installed: true,
            upToDate: existing == canonical
        )
    }

    public static func allStatuses() -> [SkillInstallStatus] {
        SkillTarget.allCases.map { status(for: $0) }
    }

    private static let embeddedFallbackSkill = """
    ---
    name: upsclr
    description: Upscale images and videos offline on macOS with Upsclr (Core ML + Apple VideoToolbox on Apple Silicon), including optical-flow frame generation. Use when asked to upscale, enlarge, sharpen, clean compression artifacts, or boost frame rate (2x, 4x, 60/120 fps) for photos, illustrations, anime, videos, or folders, or to inspect and change Upsclr defaults.
    compatibility: macOS 15+ on Apple Silicon with the upsclr CLI installed.
    metadata:
      version: "\(UpsclrInfo.version)" # x-release-please-version
    ---

    # Upsclr

    Offline Apple Silicon image and video upscaler with frame generation. The CLI and `Upsclr.app` share one engine and one config file at `~/.config/upsclr/config.json`.

    ## Binary check

    Verify `command -v upsclr`. If missing, check `/Applications/Upsclr.app/Contents/MacOS/upsclr` or ask the user to install the CLI from `Upsclr.app` settings or `upsclr install-cli`.

    Check `upsclr --help` and `upsclr upscale --help` for full flags.

    ## Pick preset and scale

    Match the preset to the source content, or leave `auto` (default) to classify offline:

    | Source type | Preset | Scale guidance |
    |---|---|---|
    | Automatic detection (default) | `auto` | Inspects EXIF, alpha, flat color fills, and micro-texture to pick `photo`, `art`, or `universal` |
    | Real photos, portraits, compressed web photos | `photo` | `4` for full detail, `2` for supersampled 2x without artifacts |
    | Illustrations, anime, digital art, icons, linework | `art` | `2` for already-clean art, `4` for small art needing heavy enlargement |
    | Mixed content, screenshots, quick batches | `universal` | `2` default fast pass, `4` for large scaling |

    Use `--width`, `--height`, or `--max-edge` when the user asks for an exact target dimension. Upsclr runs neural upscaling first and downscales cleanly with Lanczos to hit the requested size.

    ## Video upscaling and frame generation

    Supports `.mp4`, `.mov`, and `.m4v` natively via AVFoundation + VideoToolbox + Core ML (audio tracks pass through untouched unless `--no-audio` is set).

    - `--video-engine`: `auto` (default), `apple` (Apple VideoToolbox Temporal SR on macOS 26+, low flicker, up to 1080p input), or `coreml` (Upsclr Core ML models per frame, macOS 15+, any resolution, sharp for art/anime). In `auto` mode, Upsclr picks Apple Temporal SR for live-action <= 1080p when available and falls back to Core ML for art/anime, >1080p, macOS 15, or `--offline`.
    - `--fps`: `source` (default, no frame gen), `2x`, `4x`, or a target fps like `60` or `120` (uses Apple VideoToolbox Frame Rate Conversion up to 8K, with scene-cut handling).
    - `--scale 1` with `--fps 60` runs frame generation only without changing resolution.
    - `--codec`: `hevc` (default `.mp4`), `h264` (`.mp4`), or `prores` (ProRes 422 `.mov`).
    - Pre-download Apple's Temporal SR model once for offline use with `upsclr models download-apple-sr`.

    ## Run upscaling

    Pass `--json` so output paths, dimensions, fps, engine/model used, and timing return cleanly:

    ```sh
    upsclr upscale input.jpg --preset photo --scale 4 --json
    upsclr upscale art.png --preset art --scale 2 -o art_2x.png --json
    upsclr upscale ./folder --preset universal --scale 2 -o ./out --json
    upsclr upscale clip.mp4 --scale 2 --fps 60 --json
    upsclr upscale anime.mp4 --preset art --video-engine coreml --scale 2 --fps 2x --json
    upsclr upscale clip.mp4 --scale 1 --fps 60 -o clip_60fps.mp4 --json
    ```

    Notes:

    - Transparent PNGs keep clean alpha edges automatically.
    - Original ICC color profiles (sRGB, Display P3) and EXIF/IPTC metadata carry over unless `--no-metadata` is set.
    - Use `--overwrite` only when the user wants to replace existing files; otherwise Upsclr writes `<name>_upscaled.<ext>` or into `-o`.
    - If the user asks to inspect quality, open or view the output directly and verify dimensions/fps from the `--json` payload.

    ## Configure defaults

    Configuration changes apply to both the CLI and `Upsclr.app`:

    ```sh
    upsclr config show --json
    upsclr config set preset photo
    upsclr config set scale 2
    upsclr config set format png
    upsclr config set video-engine auto
    upsclr config set video-fps 2x
    upsclr config set video-codec hevc
    upsclr config set quick-action sheet
    upsclr config reset
    ```

    Manage native Finder Quick Actions with `upsclr quick-actions install | status | uninstall`. Run `upsclr models list --json` to inspect bundled and custom Core ML models, or `upsclr info --json` to check version, hardware, VideoToolbox capabilities, and install paths.
    """
}
