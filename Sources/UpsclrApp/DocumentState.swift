import AppKit
import CoreGraphics
import Foundation
import Observation
import SwiftUI
import UniformTypeIdentifiers
import UpsclrCore

enum CompareMode: String, CaseIterable {
    case split = "Split"
    case after = "After"
    case before = "Before"
}

enum ItemStatus: Equatable {
    case idle
    case running(stage: String, fraction: Double)
    case done(elapsed: Double, modelName: String)
    case failed(String)

    var isRunning: Bool {
        if case .running = self { return true }
        return false
    }
}

enum MediaPayload {
    case image(LoadedImage)
    case video(VideoMetadata)
}

@MainActor
@Observable
final class UpscaleItem: Identifiable {
    let id = UUID()
    let sourceURL: URL?
    let displayName: String
    let payload: MediaPayload
    let classification: ImageClassification
    let thumbnailNSImage: NSImage

    // Image-specific state
    var upscaledResult: UpscaleResult?
    var upscaledNSImage: NSImage?

    // Video-specific state
    var videoResult: VideoUpscaleSummary?
    var upscaledVideoURL: URL?
    var videoPreviewOriginalNSImage: NSImage?
    var videoPreviewUpscaledNSImage: NSImage?
    var videoPreviewEngineLabel: String?

    var status: ItemStatus = .idle
    var savedURL: URL?

    init(loaded: LoadedImage, displayName: String) {
        self.sourceURL = loaded.sourceURL
        self.displayName = displayName
        self.payload = .image(loaded)
        self.classification = ImageClassifier.classify(loaded)
        self.thumbnailNSImage = NSImage(
            cgImage: loaded.cgImage,
            size: NSSize(width: loaded.width, height: loaded.height)
        )
    }

    init(video: VideoMetadata, displayName: String) {
        self.sourceURL = video.url
        self.displayName = displayName
        self.payload = .video(video)
        self.classification = video.classification
        if let cg = video.previewImage {
            self.thumbnailNSImage = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
        } else {
            self.thumbnailNSImage = NSImage(systemSymbolName: "film", accessibilityDescription: "Video") ?? NSImage()
        }
    }

    var isVideo: Bool {
        if case .video = payload { return true }
        return false
    }

    var loadedImage: LoadedImage? {
        if case .image(let img) = payload { return img }
        return nil
    }

    var videoMetadata: VideoMetadata? {
        if case .video(let meta) = payload { return meta }
        return nil
    }

    var originalNSImage: NSImage {
        thumbnailNSImage
    }

    var width: Int {
        switch payload {
        case .image(let img): return img.width
        case .video(let vid): return vid.width
        }
    }

    var height: Int {
        switch payload {
        case .image(let img): return img.height
        case .video(let vid): return vid.height
        }
    }

    var hasAlpha: Bool {
        loadedImage?.hasAlpha ?? false
    }

    var isCompleted: Bool {
        upscaledResult != nil || upscaledVideoURL != nil
    }

    var colorSpaceLabel: String {
        switch payload {
        case .video(let meta):
            return meta.colorSpaceLabel
        case .image(let loaded):
            if let name = loaded.colorSpace.name as String? {
                if name.contains("DisplayP3") { return "Display P3" }
                if name.contains("sRGB") { return "sRGB" }
                if name.contains("AdobeRGB") { return "Adobe RGB" }
                if name.contains("ROMMRGB") { return "ProPhoto RGB" }
            }
            return "RGB"
        }
    }

    func clearVideoFramePreview() {
        videoPreviewOriginalNSImage = nil
        videoPreviewUpscaledNSImage = nil
        videoPreviewEngineLabel = nil
    }
}

struct PendingFileBatch {
    let urls: [URL]
    let preferredVideoScale: Int?
    let autoStart: Bool
}

/// Shared coordinator managing per-window DocumentState instances, native macOS multi-window/tabbing,
/// and global preferences / CLI / Skill / Quick Actions / VideoToolbox status.
@MainActor
@Observable
final class WindowCoordinator {
    static let shared = WindowCoordinator()

    var sessions: [UUID: DocumentState] = [:]
    var activeWindowID: UUID?
    var pendingFileBatches: [PendingFileBatch] = []
    var openNewWindowAction: (() -> Void)?

    // Quick Action floating panel & cold-launch window management
    let quickActionPanelController = QuickActionPanelController()
    let appLaunchDate = Date()
    var suppressInitialEmptyWorkspaceWindow: Bool = false
    private var workspaceWindows: [UUID: NSWindow] = [:]

    // Shared settings & environment status
    var sharedConfig: UpsclrConfig
    var availableModels: [ModelDescriptor] = []
    var videoCapabilities: VideoCapabilitiesStatus = VideoCapabilities.status()
    var isDownloadingAppleSR: Bool = false
    var appleSRDownloadProgress: Double = 0
    var cliStatus: CLIInstallStatus = CLIInstaller.cliStatus()
    var skillStatuses: [SkillInstallStatus] = SkillManager.allStatuses()
    var completionStatuses: [CompletionInstallStatus] = CLIInstaller.completionStatuses()
    var quickActionStatuses: [QuickActionInstallStatus] = QuickActionManager.allStatuses()
    var settingsMessage: String?
    var settingsMessageIsError: Bool = false

    let configStore = ConfigStore()
    private(set) var engine: UpscaleEngine
    private(set) var videoEngine: VideoUpscaleEngine

    private init() {
        let cfg = configStore.load()
        self.sharedConfig = cfg
        let customDir = cfg.customModelsDir.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let registry = ModelRegistry(customModelsDirectory: customDir)
        self.engine = UpscaleEngine(registry: registry)
        self.videoEngine = VideoUpscaleEngine(registry: registry)
        self.availableModels = registry.listModels()
    }

    var activeSession: DocumentState? {
        if let activeWindowID, let found = sessions[activeWindowID] {
            return found
        }
        return sessions.values.first
    }

    func session(for windowID: UUID) -> DocumentState {
        if let existing = sessions[windowID] {
            return existing
        }
        let created = DocumentState(windowID: windowID, coordinator: self)
        sessions[windowID] = created
        if activeWindowID == nil {
            activeWindowID = windowID
        }
        if !pendingFileBatches.isEmpty {
            let batch = pendingFileBatches.removeFirst()
            applyFileBatch(batch, to: created)
        }
        return created
    }

    func registerWorkspaceWindow(_ window: NSWindow, for windowID: UUID) {
        workspaceWindows[windowID] = window
        if suppressInitialEmptyWorkspaceWindow,
           Date().timeIntervalSince(appLaunchDate) < 4.0,
           pendingFileBatches.isEmpty,
           sessions[windowID]?.items.isEmpty == true
        {
            suppressInitialEmptyWorkspaceWindow = false
            window.orderOut(nil)
            window.close()
        }
    }

    func removeSession(for windowID: UUID) {
        sessions[windowID]?.cancelActiveTask()
        sessions[windowID]?.videoPlayer.tearDown()
        sessions.removeValue(forKey: windowID)
        workspaceWindows.removeValue(forKey: windowID)
        if activeWindowID == windowID {
            activeWindowID = sessions.keys.first
        }
    }

    func handleIncomingURLs(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        var fileURLs: [URL] = []

        for url in urls {
            if let requestID = QuickActionManager.parseQuickActionRequestID(from: url) {
                if let request = QuickActionManager.loadRequest(id: requestID, consume: true) {
                    handleQuickAction(request)
                }
            } else if url.isFileURL {
                fileURLs.append(url)
            }
        }

        if !fileURLs.isEmpty {
            handleIncomingFiles(fileURLs)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    func handleQuickAction(_ request: QuickActionRequest) {
        // Sync latest config in case CLI modified defaults before click
        sharedConfig = configStore.load()

        let effectiveBehavior: QuickActionBehavior = request.instant ? .instant : sharedConfig.quickActionBehavior

        if effectiveBehavior == .app {
            suppressInitialEmptyWorkspaceWindow = false
            openFilesInWorkspace(
                request.fileURLs,
                preferredVideoScale: request.action == .frameGen ? 1 : nil,
                autoStart: true
            )
            return
        }

        // If cold-launched purely for a Quick Action, close any untouched empty workspace window
        // so only the compact Quick Sheet appears over Finder.
        if Date().timeIntervalSince(appLaunchDate) < 3.0 && pendingFileBatches.isEmpty {
            let hasPopulatedWorkspace = sessions.values.contains { !$0.items.isEmpty }
            if !hasPopulatedWorkspace {
                if workspaceWindows.isEmpty {
                    suppressInitialEmptyWorkspaceWindow = true
                } else {
                    for (id, win) in workspaceWindows where sessions[id]?.items.isEmpty == true {
                        win.orderOut(nil)
                        win.close()
                    }
                    suppressInitialEmptyWorkspaceWindow = false
                }
            }
        }

        let noWorkspacesOpen = sessions.isEmpty
        quickActionPanelController.present(
            request: request,
            coordinator: self,
            autoRun: effectiveBehavior == .instant,
            returnFocusToFinderOnClose: noWorkspacesOpen
        )
    }

    func handleIncomingFiles(_ urls: [URL]) {
        openFilesInWorkspace(urls, preferredVideoScale: nil, autoStart: false)
    }

    func openFilesInWorkspace(
        _ urls: [URL],
        preferredVideoScale: Int?,
        autoStart: Bool
    ) {
        guard !urls.isEmpty else { return }
        suppressInitialEmptyWorkspaceWindow = false
        let batch = PendingFileBatch(urls: urls, preferredVideoScale: preferredVideoScale, autoStart: autoStart)

        if let active = activeSession, active.items.isEmpty {
            applyFileBatch(batch, to: active)
            bringWorkspaceWindowToFront(active.windowID)
            return
        }
        if let empty = sessions.values.first(where: { $0.items.isEmpty }) {
            applyFileBatch(batch, to: empty)
            activeWindowID = empty.windowID
            bringWorkspaceWindowToFront(empty.windowID)
            return
        }

        pendingFileBatches.append(batch)
        openNewWorkspaceWindow()
    }

    private func applyFileBatch(_ batch: PendingFileBatch, to session: DocumentState) {
        session.config = sharedConfig
        if let preferredVideoScale = batch.preferredVideoScale {
            session.videoScale = preferredVideoScale
            if preferredVideoScale == 1 && session.config.videoFPS == .source {
                session.config.videoFPS = .fixed(60)
            }
        } else {
            session.videoScale = sharedConfig.scale
        }
        session.openFiles(batch.urls, autoStart: batch.autoStart)
    }

    private func bringWorkspaceWindowToFront(_ windowID: UUID) {
        if let win = workspaceWindows[windowID] {
            win.makeKeyAndOrderFront(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    func openNewWorkspaceWindow() {
        suppressInitialEmptyWorkspaceWindow = false
        let existingCount = sessions.count
        if let opener = openNewWindowAction {
            opener()
        }
        // Fallback: if no SwiftUI view was mounted when opener was called, trigger File -> New Window
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if self.sessions.count == existingCount {
                self.triggerNewWindowMenuItem()
            }
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    private func triggerNewWindowMenuItem() {
        guard let mainMenu = NSApp.mainMenu else { return }
        for topItem in mainMenu.items {
            guard let submenu = topItem.submenu else { continue }
            for item in submenu.items {
                if item.keyEquivalent.lowercased() == "n",
                   item.keyEquivalentModifierMask.intersection([.command, .shift, .option, .control]) == [.command],
                   let action = item.action
                {
                    NSApp.sendAction(action, to: item.target, from: item)
                    return
                }
            }
        }
    }

    func saveSharedConfig(_ config: UpsclrConfig) {
        sharedConfig = config
        do {
            try configStore.save(config)
        } catch {
            settingsMessage = "Could not save config: \(error.localizedDescription)"
            settingsMessageIsError = true
        }
    }

    func resetSharedConfig() {
        do {
            let reset = try configStore.reset()
            sharedConfig = reset
            for session in sessions.values {
                session.config = reset
                session.explicitModelID = nil
                session.videoScale = reset.scale
            }
            settingsMessage = "Restored default settings."
            settingsMessageIsError = false
        } catch {
            settingsMessage = "Reset failed: \(error.localizedDescription)"
            settingsMessageIsError = true
        }
    }

    func reloadEnvironment() {
        let loaded = configStore.load()
        sharedConfig = loaded
        let customDir = loaded.customModelsDir.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let registry = ModelRegistry(customModelsDirectory: customDir)
        engine = UpscaleEngine(registry: registry)
        videoEngine = VideoUpscaleEngine(registry: registry)
        availableModels = registry.listModels()
        videoCapabilities = VideoCapabilities.status()
        cliStatus = CLIInstaller.cliStatus()
        skillStatuses = SkillManager.allStatuses()
        completionStatuses = CLIInstaller.completionStatuses()
        quickActionStatuses = QuickActionManager.allStatuses()
    }

    func installQuickActions() {
        do {
            let installed = try QuickActionManager.install()
            quickActionStatuses = QuickActionManager.allStatuses()
            settingsMessage = "Installed \(installed.count) Finder Quick Actions in ~/Library/Services."
            settingsMessageIsError = false
        } catch {
            settingsMessage = error.localizedDescription
            settingsMessageIsError = true
        }
    }

    func uninstallQuickActions() {
        do {
            _ = try QuickActionManager.uninstall()
            quickActionStatuses = QuickActionManager.allStatuses()
            settingsMessage = "Removed Upsclr Finder Quick Actions."
            settingsMessageIsError = false
        } catch {
            settingsMessage = error.localizedDescription
            settingsMessageIsError = true
        }
    }

    func openFinderExtensionsSettings() {
        let candidates = [
            "x-apple.systempreferences:com.apple.LoginItems-Settings.extension",
            "x-apple.systempreferences:com.apple.ExtensionsPreferences",
        ]
        for raw in candidates {
            if let url = URL(string: raw), NSWorkspace.shared.open(url) {
                return
            }
        }
    }

    func downloadAppleSRModel() {
        guard !isDownloadingAppleSR else { return }
        isDownloadingAppleSR = true
        appleSRDownloadProgress = 0
        Task {
            do {
                try await VideoCapabilities.downloadAppleSuperResolutionModel { pct in
                    Task { @MainActor in
                        self.appleSRDownloadProgress = pct
                    }
                }
                videoCapabilities = VideoCapabilities.status()
                settingsMessage = "Apple Temporal Super-Resolution model is ready."
                settingsMessageIsError = false
            } catch {
                settingsMessage = error.localizedDescription
                settingsMessageIsError = true
            }
            isDownloadingAppleSR = false
        }
    }

    func installCLILink() {
        do {
            let link = try CLIInstaller.installCLI(force: true)
            cliStatus = CLIInstaller.cliStatus()
            settingsMessage = "Linked CLI at \(link.path)"
            settingsMessageIsError = false
        } catch {
            settingsMessage = error.localizedDescription
            settingsMessageIsError = true
        }
    }

    func installSkill(target: SkillTarget) {
        do {
            let url = try SkillManager.install(to: target, force: true)
            skillStatuses = SkillManager.allStatuses()
            settingsMessage = "Installed agent skill at \(url.path)"
            settingsMessageIsError = false
        } catch {
            settingsMessage = error.localizedDescription
            settingsMessageIsError = true
        }
    }

    func installShellCompletions(shell: ShellKind) {
        guard let cliURL = CLIInstaller.locateEmbeddedCLI() else {
            settingsMessage = "Could not locate embedded upsclr CLI."
            settingsMessageIsError = true
            return
        }
        let proc = Process()
        proc.executableURL = cliURL
        proc.arguments = ["completions", "install", "--shell", shell.rawValue]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = pipe
        do {
            try proc.run()
            proc.waitUntilExit()
            completionStatuses = CLIInstaller.completionStatuses()
            let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            if proc.terminationStatus == 0 {
                settingsMessage = output.components(separatedBy: .newlines).first ?? "Installed \(shell.rawValue) completions."
                settingsMessageIsError = false
            } else {
                settingsMessage = output.trimmingCharacters(in: .whitespacesAndNewlines)
                settingsMessageIsError = true
            }
        } catch {
            settingsMessage = error.localizedDescription
            settingsMessageIsError = true
        }
    }

    func openCustomModelsFolder() {
        let dir = sharedConfig.customModelsDir.map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? ModelRegistry.defaultCustomModelsDirectory()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dir)
    }
}

/// Independent per-window document state supporting native macOS multi-window and window tabs.
@MainActor
@Observable
final class DocumentState {
    let windowID: UUID
    private unowned let coordinator: WindowCoordinator

    var items: [UpscaleItem] = []
    var selectedItemID: UUID?

    // Per-window working options (initialized from shared config, persisted on change)
    var config: UpsclrConfig
    var explicitModelID: String? = nil

    // Video-specific per-window options (allows 1x for frame-gen-only without invalidating image scale)
    var videoScale: Int
    var videoPreserveAudio: Bool = true
    var isPreviewingVideoFrame: Bool = false
    let videoPlayer = VideoPlaybackController()

    // Native inspector & viewport controls
    var isInspectorPresented: Bool = false
    var userManuallyToggledInspector: Bool = false
    var showEngineSettings: Bool = false

    var compareMode: CompareMode = .split
    var splitPosition: Double = 0.5
    var isFitMode: Bool = true
    var zoomScale: Double = 1.0
    var panOffset: CGSize = .zero
    var isPeekingOriginal: Bool = false
    var isDropTargeted: Bool = false
    var dragStartOffset: CGSize? = nil
    var gestureBaseZoom: Double? = nil

    // Run state & transient HUD toast
    var isRunning: Bool = false
    var toastMessage: String?
    var toastIsError: Bool = false
    var lastSavedURL: URL?

    private var activeTask: Task<Void, Never>?
    private var toastDismissTask: Task<Void, Never>?

    init(windowID: UUID, coordinator: WindowCoordinator) {
        self.windowID = windowID
        self.coordinator = coordinator
        self.config = coordinator.sharedConfig
        self.videoScale = coordinator.sharedConfig.scale
    }

    var availableModels: [ModelDescriptor] {
        coordinator.availableModels
    }

    var videoCapabilities: VideoCapabilitiesStatus {
        coordinator.videoCapabilities
    }

    var isDownloadingAppleSR: Bool {
        coordinator.isDownloadingAppleSR
    }

    var appleSRDownloadProgress: Double {
        coordinator.appleSRDownloadProgress
    }

    func downloadAppleSRModel() {
        coordinator.downloadAppleSRModel()
    }

    var selectedItem: UpscaleItem? {
        if let selectedItemID, let found = items.first(where: { $0.id == selectedItemID }) {
            return found
        }
        return items.first
    }

    var completedCount: Int {
        items.filter(\.isCompleted).count
    }

    var windowTitle: String {
        if let item = selectedItem {
            if items.count > 1 {
                let noun = items.allSatisfy(\.isVideo) ? "videos" : (items.contains(where: \.isVideo) ? "items" : "images")
                return "\(item.displayName) (\(items.count) \(noun))"
            }
            return item.displayName
        }
        return UpsclrInfo.appName
    }

    var windowSubtitle: String {
        guard let item = selectedItem else {
            return "Offline Core ML & VideoToolbox Upscaler"
        }
        let target = predictedOutputSize(for: item)
        if let meta = item.videoMetadata {
            let srcFPS = formatCompactFPS(meta.nominalFPS)
            let dstFPS = formatCompactFPS(config.videoFPS.resolvedTargetFPS(sourceFPS: meta.nominalFPS))
            let fpsPart = config.videoFPS.requiresInterpolation(sourceFPS: meta.nominalFPS)
                ? " · \(srcFPS) → \(dstFPS) fps"
                : " · \(srcFPS) fps"
            return "\(String(meta.width))×\(String(meta.height)) → \(String(target.width))×\(String(target.height))\(fpsPart)"
        }
        return "\(String(item.width))×\(String(item.height)) → \(String(target.width))×\(String(target.height))"
    }

    private func formatCompactFPS(_ fps: Double) -> String {
        if abs(fps.rounded() - fps) < 0.05 {
            return String(Int(fps.rounded()))
        }
        return String(format: "%.1f", fps)
    }

    func effectivePreset(for item: UpscaleItem?) -> UpscalePreset {
        if config.preset == .auto {
            return item?.classification.recommendedPreset ?? .universal
        }
        return config.preset
    }

    func resolvedModel(for item: UpscaleItem?) -> ModelDescriptor? {
        let customDir = config.customModelsDir.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let registry = ModelRegistry(customModelsDirectory: customDir)
        let preset = effectivePreset(for: item)
        let reqScale = (item?.isVideo == true) ? max(2, videoScale) : config.scale
        return try? registry.resolveModel(
            preset: preset,
            requestedScale: reqScale,
            explicitModelID: explicitModelID
        )
    }

    func resolvedVideoEngineLabel(for item: UpscaleItem) -> String {
        guard let meta = item.videoMetadata else { return "" }
        if videoScale == 1 {
            return "Original Resolution (Frame Gen Only)"
        }
        switch config.videoEngine {
        case .apple:
            if !videoCapabilities.appleSuperResolutionSupported {
                return "Apple Temporal SR (Requires macOS 26+)"
            }
            if meta.width > 1920 || meta.height > 1080 {
                return "Apple Temporal SR (Input > 1080p — switch to Core ML)"
            }
            return videoScale == 4 ? "Apple Temporal SR 4×" : "Apple Temporal SR 4× → 2× Lanczos"
        case .coreml:
            return activeModelLabel(for: item)
        case .auto:
            let preset = effectivePreset(for: item)
            if explicitModelID != nil || preset == .art {
                return activeModelLabel(for: item)
            }
            if videoCapabilities.appleSuperResolutionSupported && meta.width <= 1920 && meta.height <= 1080 {
                return videoScale == 4 ? "Apple Temporal SR 4×" : "Apple Temporal SR 4× → 2× Lanczos"
            }
            return activeModelLabel(for: item)
        }
    }

    func activeModelLabel(for item: UpscaleItem?) -> String {
        guard let model = resolvedModel(for: item) else { return "No model installed" }
        let desiredScale = (item?.isVideo == true) ? videoScale : config.scale
        if model.scale != desiredScale && explicitModelID == nil {
            return "\(model.displayName) → \(desiredScale)× Lanczos"
        }
        return model.displayName
    }

    func predictedOutputSize(for item: UpscaleItem) -> (width: Int, height: Int) {
        if item.isVideo {
            if let explicitModelID, let m = availableModels.first(where: { $0.id == explicitModelID }), videoScale != 1 {
                return (evenDim(item.width * m.scale), evenDim(item.height * m.scale))
            }
            return (evenDim(item.width * videoScale), evenDim(item.height * videoScale))
        }
        if let explicitModelID, let m = availableModels.first(where: { $0.id == explicitModelID }) {
            return (item.width * m.scale, item.height * m.scale)
        }
        return (item.width * config.scale, item.height * config.scale)
    }

    private func evenDim(_ v: Int) -> Int {
        max(2, (v + 1) & ~1)
    }

    func canRunSelectedVideo() -> Bool {
        guard let item = selectedItem, let meta = item.videoMetadata else { return true }
        let hasSpatial = videoScale > 1
        let hasFrameGen = config.videoFPS.requiresInterpolation(sourceFPS: meta.nominalFPS)
        return hasSpatial || hasFrameGen
    }

    func persistConfig() {
        coordinator.saveSharedConfig(config)
    }

    func toggleInspector() {
        userManuallyToggledInspector = true
        withAnimation(.easeInOut(duration: 0.2)) {
            isInspectorPresented.toggle()
        }
    }

    func toggleVideoPlayPause() {
        if let item = selectedItem, item.isVideo {
            if !videoPlayer.isPlaying {
                item.clearVideoFramePreview()
            }
            videoPlayer.togglePlayPause()
        }
    }

    // MARK: - Viewport & Gestures

    func resetZoomToFit() {
        withAnimation(.easeOut(duration: 0.16)) {
            isFitMode = true
            zoomScale = 1.0
            panOffset = .zero
        }
    }

    func setZoom(_ scale: Double) {
        withAnimation(.easeOut(duration: 0.14)) {
            isFitMode = false
            zoomScale = min(max(scale, 0.25), 8.0)
        }
    }

    func stepZoom(by factor: Double) {
        if isFitMode {
            isFitMode = false
            zoomScale = factor > 1 ? 1.25 : 0.75
        } else {
            zoomScale = min(max(zoomScale * factor, 0.25), 8.0)
        }
    }

    func toggleFitAndActualSize() {
        if isFitMode {
            setZoom(1.0)
        } else {
            resetZoomToFit()
        }
    }

    func applyScrollPan(deltaX: CGFloat, deltaY: CGFloat) {
        guard let item = selectedItem, !item.isVideo else { return }
        if isFitMode { return }
        panOffset = CGSize(
            width: panOffset.width + deltaX,
            height: panOffset.height + deltaY
        )
    }

    func applyPinchMagnification(_ magnification: CGFloat) {
        guard let item = selectedItem, !item.isVideo else { return }
        let factor = Double(1.0 + magnification)
        if isFitMode {
            isFitMode = false
            zoomScale = min(max(factor, 0.25), 8.0)
        } else {
            zoomScale = min(max(zoomScale * factor, 0.25), 8.0)
        }
    }

    // MARK: - Loading Images & Videos

    func presentOpenPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = UpsclrInfo.allSupportedInputTypes
        panel.message = "Choose images, videos, or folders to upscale offline"
        if panel.runModal() == .OK {
            openFiles(panel.urls)
        }
    }

    func openFiles(_ urls: [URL], autoStart: Bool = false) {
        let fm = FileManager.default
        var mediaURLs: [URL] = []

        for url in urls {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                if let entries = try? fm.contentsOfDirectory(
                    at: url,
                    includingPropertiesForKeys: nil,
                    options: [.skipsHiddenFiles]
                ) {
                    for entry in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                        if UpsclrInfo.isSupportedMediaURL(entry) {
                            mediaURLs.append(entry)
                        }
                    }
                }
            } else if UpsclrInfo.isSupportedMediaURL(url) {
                mediaURLs.append(url)
            }
        }

        guard !mediaURLs.isEmpty else {
            showToast("No supported image or video files found.", isError: true)
            return
        }

        let wasEmpty = items.isEmpty
        var firstAdded: UUID?
        var failures = 0
        var pendingVideoURLs: [URL] = []

        for url in mediaURLs {
            if let existing = items.first(where: { $0.sourceURL?.standardizedFileURL == url.standardizedFileURL }) {
                if firstAdded == nil { firstAdded = existing.id }
                continue
            }
            if UpsclrInfo.isVideoURL(url) {
                pendingVideoURLs.append(url)
            } else {
                do {
                    let loaded = try ImageIOHelper.load(from: url)
                    let item = UpscaleItem(loaded: loaded, displayName: url.lastPathComponent)
                    items.append(item)
                    if firstAdded == nil { firstAdded = item.id }
                } catch {
                    failures += 1
                }
            }
        }

        if let firstAdded {
            selectedItemID = firstAdded
            isFitMode = true
            zoomScale = 1.0
            panOffset = .zero
            if wasEmpty && !userManuallyToggledInspector {
                withAnimation(.easeInOut(duration: 0.2)) {
                    isInspectorPresented = true
                }
            }
        }

        if !pendingVideoURLs.isEmpty {
            Task {
                var videoFailures = 0
                var firstVideoID: UUID?
                for vURL in pendingVideoURLs {
                    do {
                        let meta = try await VideoProbe.inspect(url: vURL)
                        let item = UpscaleItem(video: meta, displayName: vURL.lastPathComponent)
                        items.append(item)
                        if firstVideoID == nil { firstVideoID = item.id }
                    } catch {
                        videoFailures += 1
                    }
                }
                if firstAdded == nil, let firstVideoID {
                    selectedItemID = firstVideoID
                    isFitMode = true
                    zoomScale = 1.0
                    panOffset = .zero
                    if wasEmpty && !userManuallyToggledInspector {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            isInspectorPresented = true
                        }
                    }
                }
                if videoFailures > 0 {
                    showToast("Skipped \(videoFailures) unreadable video file(s).", isError: true)
                }
                if autoStart && !items.isEmpty && !isRunning {
                    upscaleAll()
                }
            }
        } else if autoStart && !items.isEmpty && !isRunning {
            upscaleAll()
        }

        if failures > 0 {
            showToast("Skipped \(failures) unreadable file(s).", isError: true)
        }
    }

    func pasteFromClipboard() {
        let pb = NSPasteboard.general
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty
        {
            openFiles(urls)
            return
        }
        if let nsImage = NSImage(pasteboard: pb),
           let cgImage = nsImage.cgImage(forProposedRect: nil, context: nil, hints: nil)
        {
            let wasEmpty = items.isEmpty
            let loaded = ImageIOHelper.load(cgImage: cgImage, sourceURL: nil)
            let name = "Clipboard \(items.count + 1).png"
            let item = UpscaleItem(loaded: loaded, displayName: name)
            items.append(item)
            selectedItemID = item.id
            isFitMode = true
            zoomScale = 1.0
            panOffset = .zero
            if wasEmpty && !userManuallyToggledInspector {
                withAnimation(.easeInOut(duration: 0.2)) {
                    isInspectorPresented = true
                }
            }
            return
        }
        showToast("Clipboard has no image or video.", isError: true)
    }

    func removeItem(_ item: UpscaleItem) {
        guard !isRunning else { return }
        cleanupTempVideo(for: item)
        items.removeAll { $0.id == item.id }
        if selectedItemID == item.id {
            selectedItemID = items.first?.id
            if selectedItem?.isVideo != true {
                videoPlayer.tearDown()
            }
        }
    }

    func clearAll() {
        guard !isRunning else { return }
        for item in items {
            cleanupTempVideo(for: item)
        }
        videoPlayer.tearDown()
        items.removeAll()
        selectedItemID = nil
        toastMessage = nil
        if !userManuallyToggledInspector {
            withAnimation(.easeInOut(duration: 0.2)) {
                isInspectorPresented = false
            }
        }
    }

    private func cleanupTempVideo(for item: UpscaleItem) {
        if let tmpURL = item.upscaledVideoURL, tmpURL.path.contains("upsclr-video-preview") {
            try? FileManager.default.removeItem(at: tmpURL)
        }
    }

    // MARK: - Single-Frame Video Preview

    func previewCurrentVideoFrame() {
        guard let item = selectedItem, let meta = item.videoMetadata, !isRunning, !isPreviewingVideoFrame else {
            return
        }
        videoPlayer.pause()
        isPreviewingVideoFrame = true
        let timestamp = videoPlayer.currentTime
        let opts = currentVideoOptions()
        let vEngine = coordinator.videoEngine

        Task {
            do {
                let preview = try await vEngine.previewFrame(
                    inputURL: meta.url,
                    atSeconds: timestamp,
                    options: opts
                )
                item.videoPreviewOriginalNSImage = NSImage(
                    cgImage: preview.original,
                    size: NSSize(width: preview.original.width, height: preview.original.height)
                )
                item.videoPreviewUpscaledNSImage = NSImage(
                    cgImage: preview.upscaled,
                    size: NSSize(width: preview.upscaled.width, height: preview.upscaled.height)
                )
                item.videoPreviewEngineLabel = preview.engineLabel
                compareMode = .split
            } catch {
                showToast("Preview failed: \(error.localizedDescription)", isError: true)
            }
            isPreviewingVideoFrame = false
        }
    }

    // MARK: - Upscaling

    func upscaleSelected() {
        guard let item = selectedItem else { return }
        runUpscale(for: [item])
    }

    func upscaleAll() {
        guard !items.isEmpty else { return }
        runUpscale(for: items)
    }

    func cancelActiveTask() {
        activeTask?.cancel()
        activeTask = nil
        isRunning = false
        for item in items where item.status.isRunning {
            item.status = .idle
        }
    }

    private func currentVideoOptions() -> VideoUpscaleOptions {
        VideoUpscaleOptions(
            preset: config.preset,
            scale: videoScale,
            modelID: explicitModelID,
            targetSize: TargetSize(),
            engine: config.videoEngine,
            frameRateTarget: config.videoFPS,
            codec: config.videoCodec,
            quality: config.quality,
            preserveAudio: videoPreserveAudio,
            allowAppleModelDownload: true,
            tileSize: config.tileSize,
            tileOverlap: config.tileOverlap,
            compute: config.compute
        )
    }

    private func runUpscale(for targets: [UpscaleItem]) {
        guard !isRunning else { return }
        persistConfig()
        isRunning = true

        let imageOptions = UpscaleOptions(
            preset: config.preset,
            scale: config.scale,
            modelID: explicitModelID,
            targetSize: TargetSize(),
            format: config.format,
            quality: config.quality,
            tileSize: config.tileSize,
            tileOverlap: config.tileOverlap,
            compute: config.compute,
            preserveMetadata: config.preserveMetadata
        )
        let videoOptions = currentVideoOptions()
        let currentImageEngine = coordinator.engine
        let currentVideoEngine = coordinator.videoEngine

        activeTask = Task {
            for item in targets {
                if Task.isCancelled { break }
                selectedItemID = item.id
                item.status = .running(stage: "Starting", fraction: 0.02)

                do {
                    switch item.payload {
                    case .image(let loaded):
                        let result = try await currentImageEngine.upscale(
                            loaded: loaded,
                            options: imageOptions,
                            onProgress: { progress in
                                Task { @MainActor in
                                    item.status = .running(stage: progress.stage, fraction: progress.fraction)
                                }
                            }
                        )
                        item.upscaledResult = result
                        item.upscaledNSImage = NSImage(
                            cgImage: result.image,
                            size: NSSize(width: result.outputWidth, height: result.outputHeight)
                        )
                        item.status = .done(elapsed: result.elapsedSeconds, modelName: result.model.displayName)

                    case .video(let meta):
                        videoPlayer.pause()
                        cleanupTempVideo(for: item)
                        let previewDir = FileManager.default.temporaryDirectory
                            .appendingPathComponent("upsclr-video-preview", isDirectory: true)
                        try FileManager.default.createDirectory(at: previewDir, withIntermediateDirectories: true)
                        let base = (item.displayName as NSString).deletingPathExtension
                        let outURL = previewDir.appendingPathComponent("\(base)-\(UUID().uuidString).\(videoOptions.codec.fileExtension)")

                        let summary = try await currentVideoEngine.upscaleVideo(
                            inputURL: meta.url,
                            outputURL: outURL,
                            overwrite: true,
                            options: videoOptions,
                            onProgress: { progress in
                                Task { @MainActor in
                                    var label = progress.stage
                                    if let pfps = progress.processingFPS, pfps > 0.05 {
                                        label += String(format: " · %.1f fps", pfps)
                                        if let eta = progress.etaSeconds, eta >= 1.0 {
                                            label += String(format: " · %.0fs left", eta)
                                        }
                                    }
                                    item.status = .running(stage: label, fraction: progress.fraction)
                                }
                            }
                        )
                        item.clearVideoFramePreview()
                        item.videoResult = summary
                        item.upscaledVideoURL = outURL
                        let label = summary.frameGenUsed
                            ? "\(summary.modelName) · \(Int(summary.outputFPS.rounded())) fps"
                            : summary.modelName
                        item.status = .done(elapsed: summary.elapsedSeconds, modelName: label)
                        coordinator.videoCapabilities = VideoCapabilities.status()
                    }
                } catch is CancellationError {
                    item.status = .idle
                    break
                } catch {
                    item.status = .failed(error.localizedDescription)
                    showToast(error.localizedDescription, isError: true)
                }
            }
            isRunning = false
            activeTask = nil
        }
    }

    // MARK: - Exporting

    func saveSelected() {
        guard let item = selectedItem else { return }

        if let upscaledVideoURL = item.upscaledVideoURL, let summary = item.videoResult {
            let codec = VideoCodec(rawValue: summary.codec) ?? config.videoCodec
            let ext = codec.fileExtension
            let base = (item.displayName as NSString).deletingPathExtension

            let panel = NSSavePanel()
            panel.nameFieldStringValue = "\(base)\(config.outputSuffix).\(ext)"
            panel.allowedContentTypes = [codec.utType]
            if let srcDir = item.sourceURL?.deletingLastPathComponent() {
                panel.directoryURL = srcDir
            }

            guard panel.runModal() == .OK, let dest = panel.url else { return }
            do {
                let fm = FileManager.default
                if fm.fileExists(atPath: dest.path) {
                    try fm.removeItem(at: dest)
                }
                try fm.copyItem(at: upscaledVideoURL, to: dest)
                item.savedURL = dest
                lastSavedURL = dest
                showToast("Saved \(dest.lastPathComponent)", isError: false)
            } catch {
                showToast("Save failed: \(error.localizedDescription)", isError: true)
            }
            return
        }

        guard let result = item.upscaledResult else { return }
        let ext = result.resolvedFormat.fileExtension ?? "png"
        let base = (item.displayName as NSString).deletingPathExtension

        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(base)\(config.outputSuffix).\(ext)"
        if let ut = result.resolvedFormat.utType {
            panel.allowedContentTypes = [ut]
        }
        if let srcDir = item.sourceURL?.deletingLastPathComponent() {
            panel.directoryURL = srcDir
        }

        guard panel.runModal() == .OK, let dest = panel.url else { return }
        do {
            try ImageIOHelper.save(
                result.image,
                to: dest,
                format: result.resolvedFormat,
                quality: config.quality,
                originalMetadata: result.metadata,
                preserveMetadata: config.preserveMetadata
            )
            item.savedURL = dest
            lastSavedURL = dest
            showToast("Saved \(dest.lastPathComponent)", isError: false)
        } catch {
            showToast("Save failed: \(error.localizedDescription)", isError: true)
        }
    }

    func exportAll() {
        let ready = items.filter(\.isCompleted)
        guard !ready.isEmpty else { return }

        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Export Here"
        panel.message = "Choose folder for \(ready.count) processed item(s)"
        guard panel.runModal() == .OK, let folder = panel.url else { return }

        let fm = FileManager.default
        var exported = 0
        var lastURL: URL?
        for item in ready {
            let base = (item.displayName as NSString).deletingPathExtension
            if let videoURL = item.upscaledVideoURL, let summary = item.videoResult {
                let codec = VideoCodec(rawValue: summary.codec) ?? config.videoCodec
                let dest = folder.appendingPathComponent("\(base)\(config.outputSuffix).\(codec.fileExtension)")
                do {
                    if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
                    try fm.copyItem(at: videoURL, to: dest)
                    item.savedURL = dest
                    lastURL = dest
                    exported += 1
                } catch {
                    showToast("Failed saving \(item.displayName): \(error.localizedDescription)", isError: true)
                    return
                }
            } else if let result = item.upscaledResult {
                let ext = result.resolvedFormat.fileExtension ?? "png"
                let dest = folder.appendingPathComponent("\(base)\(config.outputSuffix).\(ext)")
                do {
                    try ImageIOHelper.save(
                        result.image,
                        to: dest,
                        format: result.resolvedFormat,
                        quality: config.quality,
                        originalMetadata: result.metadata,
                        preserveMetadata: config.preserveMetadata
                    )
                    item.savedURL = dest
                    lastURL = dest
                    exported += 1
                } catch {
                    showToast("Failed saving \(item.displayName): \(error.localizedDescription)", isError: true)
                    return
                }
            }
        }
        lastSavedURL = lastURL
        showToast("Exported \(exported) item(s) to \(folder.lastPathComponent)", isError: false)
    }

    func copySelectedToClipboard() {
        guard let nsImage = selectedItem?.upscaledNSImage else { return }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([nsImage])
        showToast("Copied upscaled image", isError: false)
    }

    func revealLastSavedInFinder() {
        if let url = selectedItem?.savedURL ?? lastSavedURL {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    func showToast(_ message: String, isError: Bool) {
        toastDismissTask?.cancel()
        withAnimation(.easeOut(duration: 0.18)) {
            toastMessage = message
            toastIsError = isError
        }
        if !isError {
            toastDismissTask = Task {
                try? await Task.sleep(for: .seconds(3.5))
                if !Task.isCancelled {
                    withAnimation(.easeIn(duration: 0.2)) {
                        toastMessage = nil
                    }
                }
            }
        }
    }
}
