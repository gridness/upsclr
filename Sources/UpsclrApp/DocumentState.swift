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

@MainActor
@Observable
final class UpscaleItem: Identifiable {
    let id = UUID()
    let sourceURL: URL?
    let displayName: String
    let loaded: LoadedImage
    let classification: ImageClassification
    let originalNSImage: NSImage
    var upscaledResult: UpscaleResult?
    var upscaledNSImage: NSImage?
    var status: ItemStatus = .idle
    var savedURL: URL?

    init(loaded: LoadedImage, displayName: String) {
        self.sourceURL = loaded.sourceURL
        self.displayName = displayName
        self.loaded = loaded
        self.classification = ImageClassifier.classify(loaded)
        self.originalNSImage = NSImage(
            cgImage: loaded.cgImage,
            size: NSSize(width: loaded.width, height: loaded.height)
        )
    }

    var colorSpaceLabel: String {
        if let name = loaded.colorSpace.name as String? {
            if name.contains("DisplayP3") { return "Display P3" }
            if name.contains("sRGB") { return "sRGB" }
            if name.contains("AdobeRGB") { return "Adobe RGB" }
            if name.contains("ROMMRGB") { return "ProPhoto RGB" }
        }
        return "RGB"
    }
}

/// Shared coordinator managing per-window DocumentState instances, native macOS multi-window/tabbing,
/// and global preferences / CLI / Skill status.
@MainActor
@Observable
final class WindowCoordinator {
    static let shared = WindowCoordinator()

    var sessions: [UUID: DocumentState] = [:]
    var activeWindowID: UUID?
    var pendingFileBatches: [[URL]] = []
    var openNewWindowAction: (() -> Void)?

    // Shared settings & environment status
    var sharedConfig: UpsclrConfig
    var availableModels: [ModelDescriptor] = []
    var cliStatus: CLIInstallStatus = CLIInstaller.cliStatus()
    var skillStatuses: [SkillInstallStatus] = SkillManager.allStatuses()
    var completionStatuses: [CompletionInstallStatus] = CLIInstaller.completionStatuses()
    var settingsMessage: String?
    var settingsMessageIsError: Bool = false

    let configStore = ConfigStore()
    private(set) var engine: UpscaleEngine

    private init() {
        let cfg = configStore.load()
        self.sharedConfig = cfg
        let customDir = cfg.customModelsDir.map { URL(fileURLWithPath: $0, isDirectory: true) }
        let registry = ModelRegistry(customModelsDirectory: customDir)
        self.engine = UpscaleEngine(registry: registry)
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
            created.openFiles(batch)
        }
        return created
    }

    func removeSession(for windowID: UUID) {
        sessions[windowID]?.cancelActiveTask()
        sessions.removeValue(forKey: windowID)
        if activeWindowID == windowID {
            activeWindowID = sessions.keys.first
        }
    }

    func handleIncomingFiles(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        // Reuse the active empty window if available, otherwise open a new native tab/window
        if let active = activeSession, active.items.isEmpty {
            active.openFiles(urls)
            return
        }
        if let empty = sessions.values.first(where: { $0.items.isEmpty }) {
            empty.openFiles(urls)
            activeWindowID = empty.windowID
            return
        }
        if let opener = openNewWindowAction {
            pendingFileBatches.append(urls)
            opener()
        } else if let active = activeSession {
            active.openFiles(urls)
        } else {
            pendingFileBatches.append(urls)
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
        availableModels = registry.listModels()
        cliStatus = CLIInstaller.cliStatus()
        skillStatuses = SkillManager.allStatuses()
        completionStatuses = CLIInstaller.completionStatuses()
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
    }

    var availableModels: [ModelDescriptor] {
        coordinator.availableModels
    }

    var selectedItem: UpscaleItem? {
        if let selectedItemID, let found = items.first(where: { $0.id == selectedItemID }) {
            return found
        }
        return items.first
    }

    var completedCount: Int {
        items.filter { $0.upscaledResult != nil }.count
    }

    var windowTitle: String {
        if let item = selectedItem {
            if items.count > 1 {
                return "\(item.displayName) (\(items.count) images)"
            }
            return item.displayName
        }
        return UpsclrInfo.appName
    }

    var windowSubtitle: String {
        guard let item = selectedItem else {
            return "Offline Core ML Upscaler"
        }
        let target = predictedOutputSize(for: item)
        return "\(String(item.loaded.width))×\(String(item.loaded.height)) → \(String(target.width))×\(String(target.height))"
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
        return try? registry.resolveModel(
            preset: preset,
            requestedScale: config.scale,
            explicitModelID: explicitModelID
        )
    }

    func activeModelLabel(for item: UpscaleItem?) -> String {
        guard let model = resolvedModel(for: item) else { return "No model installed" }
        if model.scale != config.scale && explicitModelID == nil {
            return "\(model.displayName) → \(config.scale)× Lanczos"
        }
        return model.displayName
    }

    func predictedOutputSize(for item: UpscaleItem) -> (width: Int, height: Int) {
        if let explicitModelID, let m = availableModels.first(where: { $0.id == explicitModelID }) {
            return (item.loaded.width * m.scale, item.loaded.height * m.scale)
        }
        return (item.loaded.width * config.scale, item.loaded.height * config.scale)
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
        guard selectedItem != nil else { return }
        if isFitMode {
            // Only pan when zoomed beyond fit, or allow subtle offset when user drags
            return
        }
        panOffset = CGSize(
            width: panOffset.width + deltaX,
            height: panOffset.height + deltaY
        )
    }

    func applyPinchMagnification(_ magnification: CGFloat) {
        guard selectedItem != nil else { return }
        let factor = Double(1.0 + magnification)
        if isFitMode {
            isFitMode = false
            zoomScale = min(max(factor, 0.25), 8.0)
        } else {
            zoomScale = min(max(zoomScale * factor, 0.25), 8.0)
        }
    }

    // MARK: - Loading Images

    func presentOpenPanel() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = UpsclrInfo.supportedInputTypes
        panel.message = "Choose images or folders to upscale offline"
        if panel.runModal() == .OK {
            openFiles(panel.urls)
        }
    }

    func openFiles(_ urls: [URL]) {
        let fm = FileManager.default
        var imageURLs: [URL] = []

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
                        if UpsclrInfo.supportedExtensions.contains(entry.pathExtension.lowercased()) {
                            imageURLs.append(entry)
                        }
                    }
                }
            } else if UpsclrInfo.supportedExtensions.contains(url.pathExtension.lowercased()) {
                imageURLs.append(url)
            }
        }

        guard !imageURLs.isEmpty else {
            showToast("No supported image files found.", isError: true)
            return
        }

        let wasEmpty = items.isEmpty
        var firstAdded: UUID?
        var failures = 0
        for url in imageURLs {
            if let existing = items.first(where: { $0.sourceURL?.standardizedFileURL == url.standardizedFileURL }) {
                if firstAdded == nil { firstAdded = existing.id }
                continue
            }
            do {
                let loaded = try ImageIOHelper.load(from: url)
                let item = UpscaleItem(loaded: loaded, displayName: url.lastPathComponent)
                items.append(item)
                if firstAdded == nil { firstAdded = item.id }
            } catch {
                failures += 1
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
        showToast("Clipboard has no image.", isError: true)
    }

    func removeItem(_ item: UpscaleItem) {
        guard !isRunning else { return }
        items.removeAll { $0.id == item.id }
        if selectedItemID == item.id {
            selectedItemID = items.first?.id
        }
    }

    func clearAll() {
        guard !isRunning else { return }
        items.removeAll()
        selectedItemID = nil
        toastMessage = nil
        if !userManuallyToggledInspector {
            withAnimation(.easeInOut(duration: 0.2)) {
                isInspectorPresented = false
            }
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

    private func runUpscale(for targets: [UpscaleItem]) {
        guard !isRunning else { return }
        persistConfig()
        isRunning = true

        let options = UpscaleOptions(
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
        let currentEngine = coordinator.engine

        activeTask = Task {
            for item in targets {
                if Task.isCancelled { break }
                selectedItemID = item.id
                item.status = .running(stage: "Starting", fraction: 0.03)

                do {
                    let result = try await currentEngine.upscale(
                        loaded: item.loaded,
                        options: options,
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
        guard let item = selectedItem, let result = item.upscaledResult else { return }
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
        let ready = items.filter { $0.upscaledResult != nil }
        guard !ready.isEmpty else { return }

        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.prompt = "Export Here"
        panel.message = "Choose folder for \(ready.count) upscaled image(s)"
        guard panel.runModal() == .OK, let folder = panel.url else { return }

        var exported = 0
        var lastURL: URL?
        for item in ready {
            guard let result = item.upscaledResult else { continue }
            let ext = result.resolvedFormat.fileExtension ?? "png"
            let base = (item.displayName as NSString).deletingPathExtension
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
        lastSavedURL = lastURL
        showToast("Exported \(exported) image(s) to \(folder.lastPathComponent)", isError: false)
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
