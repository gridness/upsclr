import AppKit
import CoreGraphics
import Foundation
import ImageIO
import Observation
import SwiftUI
import UniformTypeIdentifiers
import UpsclrCore
@preconcurrency import UserNotifications

// MARK: - Quick Action Entry Metadata

struct QuickActionMediaEntry: Identifiable, @unchecked Sendable {
    let id = UUID()
    let url: URL
    let displayName: String
    let isVideo: Bool
    let width: Int
    let height: Int
    let nominalFPS: Double?
    let classification: ImageClassification?
    let thumbnail: NSImage?
}

enum QuickActionPhase: Equatable {
    case loading
    case configuring
    case running(index: Int, total: Int, filename: String, stage: String, fraction: Double)
    case completed(outputs: [URL], summary: String, elapsed: Double)
    case failed(String)
}

// MARK: - Session State

@MainActor
@Observable
final class QuickActionSession {
    let request: QuickActionRequest
    private unowned let coordinator: WindowCoordinator

    var phase: QuickActionPhase = .loading
    var entries: [QuickActionMediaEntry] = []
    var skippedCount: Int = 0

    // Editable Quick Sheet options
    var preset: UpscalePreset
    var imageScale: Int
    var imageFormat: OutputFormat
    var videoScale: Int
    var videoFPS: FrameRateTarget
    var videoEngine: VideoEnginePreference
    var videoCodec: VideoCodec
    var videoPreserveAudio: Bool = true

    var onDismiss: (() -> Void)?
    var onPhaseChanged: ((QuickActionPhase) -> Void)?

    private var activeTask: Task<Void, Never>?
    private var autoDismissTask: Task<Void, Never>?
    private var activeFileProgress: Progress?
    private var activePlaceholderURL: URL?
    private var activeTempURL: URL?

    init(request: QuickActionRequest, coordinator: WindowCoordinator) {
        self.request = request
        self.coordinator = coordinator

        let cfg = coordinator.sharedConfig
        self.preset = cfg.preset
        self.imageScale = cfg.scale
        self.imageFormat = cfg.format
        self.videoEngine = cfg.videoEngine
        self.videoCodec = cfg.videoCodec

        switch request.action {
        case .upscale:
            self.videoScale = cfg.scale
            self.videoFPS = cfg.videoFPS
        case .frameGen:
            self.videoScale = 1
            self.videoFPS = cfg.videoFPS == .source ? .fixed(60) : cfg.videoFPS
        }
    }

    var hasImages: Bool { entries.contains { !$0.isVideo } }
    var hasVideos: Bool { entries.contains { $0.isVideo } }
    var isVideoOnly: Bool { !entries.isEmpty && !hasImages && hasVideos }
    var isImageOnly: Bool { !entries.isEmpty && hasImages && !hasVideos }
    var isMixed: Bool { hasImages && hasVideos }

    var videoCapabilities: VideoCapabilitiesStatus { coordinator.videoCapabilities }

    var panelTitle: String {
        request.action.displayName
    }

    var primaryButtonTitle: String {
        if entries.count > 1 {
            return isVideoOnly && videoScale == 1 ? "Generate All" : "Upscale All"
        }
        if isVideoOnly && videoScale == 1 {
            return "Generate FPS"
        }
        return "Upscale"
    }

    var canRun: Bool {
        guard !entries.isEmpty else { return false }
        if isVideoOnly {
            if videoScale > 1 { return true }
            if let firstFPS = entries.first?.nominalFPS {
                return videoFPS.requiresInterpolation(sourceFPS: firstFPS)
            }
            return videoFPS != .source
        }
        return !coordinator.availableModels.isEmpty
    }

    var headerTitle: String {
        guard let first = entries.first else {
            return request.action.displayName
        }
        if entries.count == 1 {
            return first.displayName
        }
        let imageCount = entries.filter { !$0.isVideo }.count
        let videoCount = entries.count - imageCount
        if imageCount > 0 && videoCount > 0 {
            return "\(entries.count) Items (\(imageCount) images, \(videoCount) videos)"
        }
        let noun = videoCount > 0 ? "Videos" : "Images"
        return "\(entries.count) \(noun)"
    }

    var headerSubtitle: String {
        guard let first = entries.first else { return "Inspecting selection…" }
        if entries.count > 1 {
            let folder = first.url.deletingLastPathComponent().lastPathComponent
            let skipNote = skippedCount > 0 ? " · \(skippedCount) unsupported skipped" : ""
            return "In \(folder)\(skipNote)"
        }
        let outDims = predictedOutputDimensions(for: first)
        if first.isVideo, let srcFPS = first.nominalFPS {
            let dstFPS = videoFPS.resolvedTargetFPS(sourceFPS: srcFPS)
            let fpsPart = videoFPS.requiresInterpolation(sourceFPS: srcFPS)
                ? " · \(formatFPS(srcFPS)) → \(formatFPS(dstFPS)) fps"
                : " · \(formatFPS(srcFPS)) fps"
            return "\(first.width)×\(first.height) → \(outDims.width)×\(outDims.height)\(fpsPart)"
        }
        return "\(first.width)×\(first.height) → \(outDims.width)×\(outDims.height)"
    }

    var autoPresetLabel: String {
        if preset != .auto {
            return preset.displayName
        }
        if let first = entries.first {
            if first.isVideo,
               videoEngine != .coreml,
               first.classification?.recommendedPreset != .art,
               videoCapabilities.appleSuperResolutionSupported,
               first.width <= 1920, first.height <= 1080
            {
                return "Auto · Apple SR"
            }
            if let rec = first.classification?.recommendedPreset {
                return "Auto · \(rec.displayName)"
            }
        }
        return "Auto"
    }

    var outputPreviewDescription: String {
        guard let first = entries.first else { return "Saves next to original" }
        let suffix = coordinator.sharedConfig.outputSuffix
        if entries.count == 1 {
            let outURL = plannedOutputURL(for: first, baseSuffix: suffix)
            return "Saves next to original as \(outURL.lastPathComponent)"
        }
        let pattern = isVideoOnly && videoScale == 1 && videoFPS != .source
            ? "*_\(videoFPS.rawString).\(videoCodec.fileExtension)"
            : "*\(suffix.isEmpty ? "_upscaled" : suffix)"
        return "Saves \(entries.count) files next to originals (\(pattern))"
    }

    private func predictedOutputDimensions(for entry: QuickActionMediaEntry) -> (width: Int, height: Int) {
        if entry.isVideo {
            let s = videoScale
            return (evenDim(entry.width * s), evenDim(entry.height * s))
        }
        return (entry.width * imageScale, entry.height * imageScale)
    }

    private func evenDim(_ v: Int) -> Int {
        max(2, (v + 1) & ~1)
    }

    private func formatFPS(_ fps: Double) -> String {
        if abs(fps.rounded() - fps) < 0.05 {
            return String(Int(fps.rounded()))
        }
        return String(format: "%.1f", fps)
    }

    private func plannedOutputURL(for entry: QuickActionMediaEntry, baseSuffix: String) -> URL {
        if entry.isVideo {
            let suffix = QuickActionManager.outputSuffixForVideo(
                baseSuffix: baseSuffix,
                scale: videoScale,
                targetFPS: videoFPS,
                sourceFPS: entry.nominalFPS ?? 30
            )
            return QuickActionManager.uniqueOutputURL(
                for: entry.url,
                suffix: suffix,
                fileExtension: videoCodec.fileExtension
            )
        } else {
            let ext: String
            if let explicit = imageFormat.fileExtension {
                ext = explicit
            } else {
                let ut = UTType(filenameExtension: entry.url.pathExtension)
                let resolved = imageFormat.resolved(forInputType: ut, hasAlpha: false)
                ext = resolved.fileExtension ?? "png"
            }
            return QuickActionManager.uniqueOutputURL(
                for: entry.url,
                suffix: baseSuffix,
                fileExtension: ext
            )
        }
    }

    // MARK: - Lifecycle

    func prepare(autoRun: Bool) {
        setPhase(.loading)
        activeTask = Task {
            let resolved = await inspectIncomingFiles(request.fileURLs, action: request.action)
            if Task.isCancelled { return }

            self.entries = resolved.entries
            self.skippedCount = resolved.skipped

            guard !entries.isEmpty else {
                let kindDesc = request.action == .frameGen ? "supported video" : "supported image or video"
                setPhase(.failed("No \(kindDesc) files in selection."))
                return
            }

            // Pick a smart default FPS when launched via Frame Gen with Upsclr
            if request.action == .frameGen, coordinator.sharedConfig.videoFPS == .source,
               let firstFPS = entries.first?.nominalFPS
            {
                if firstFPS <= 35 {
                    self.videoFPS = .fixed(60)
                } else {
                    self.videoFPS = .multiplier(2)
                }
            }

            if autoRun {
                startProcessing()
            } else {
                setPhase(.configuring)
            }
        }
    }

    func openInFullApp() {
        cancel(dismissAfter: false)
        let urls = entries.isEmpty ? request.fileURLs : entries.map(\.url)
        var config = coordinator.sharedConfig
        config.preset = preset
        config.scale = imageScale
        config.format = imageFormat
        config.videoEngine = videoEngine
        config.videoCodec = videoCodec
        config.videoFPS = videoFPS
        coordinator.saveSharedConfig(config)
        coordinator.openFilesInWorkspace(
            urls,
            preferredVideoScale: hasVideos ? videoScale : nil,
            autoStart: false
        )
        onDismiss?()
    }

    func startProcessing() {
        guard canRun else { return }
        autoDismissTask?.cancel()

        // Persist user's last-chosen quick options into shared config so CLI/App stay in sync
        // (preserve image scale when user ran 1x video frame-gen-only).
        var updatedConfig = coordinator.sharedConfig
        updatedConfig.preset = preset
        if hasImages {
            updatedConfig.scale = imageScale
            updatedConfig.format = imageFormat
        }
        if hasVideos {
            if videoScale == 2 || videoScale == 4 {
                updatedConfig.scale = videoScale
            }
            updatedConfig.videoEngine = videoEngine
            updatedConfig.videoCodec = videoCodec
            if request.action == .upscale || videoFPS != .source {
                updatedConfig.videoFPS = videoFPS
            }
        }
        coordinator.saveSharedConfig(updatedConfig)

        let targets = entries
        let total = targets.count
        let imageEngine = coordinator.engine
        let videoEngineInstance = coordinator.videoEngine
        let baseSuffix = updatedConfig.outputSuffix

        let imageOpts = UpscaleOptions(
            preset: preset,
            scale: imageScale,
            modelID: nil,
            targetSize: TargetSize(),
            format: imageFormat,
            quality: updatedConfig.quality,
            tileSize: updatedConfig.tileSize,
            tileOverlap: updatedConfig.tileOverlap,
            compute: updatedConfig.compute,
            preserveMetadata: updatedConfig.preserveMetadata
        )

        let videoOpts = VideoUpscaleOptions(
            preset: preset,
            scale: videoScale,
            modelID: nil,
            targetSize: TargetSize(),
            engine: videoEngine,
            frameRateTarget: videoFPS,
            codec: videoCodec,
            quality: updatedConfig.quality,
            preserveAudio: videoPreserveAudio,
            allowAppleModelDownload: true,
            tileSize: updatedConfig.tileSize,
            tileOverlap: updatedConfig.tileOverlap,
            compute: updatedConfig.compute
        )

        let startTime = CFAbsoluteTimeGetCurrent()
        setPhase(.running(index: 1, total: total, filename: targets[0].displayName, stage: "Starting", fraction: 0.02))

        activeTask = Task {
            var outputs: [URL] = []
            var lastDetail = ""

            for (idx, entry) in targets.enumerated() {
                if Task.isCancelled { break }
                let oneBased = idx + 1
                setPhase(.running(index: oneBased, total: total, filename: entry.displayName, stage: "Preparing", fraction: 0.03))

                let destURL = plannedOutputURL(for: entry, baseSuffix: baseSuffix)
                let tempURL = destURL.deletingLastPathComponent()
                    .appendingPathComponent(".upsclr-tmp-\(UUID().uuidString).\(destURL.pathExtension)")

                do {
                    try beginFinderProgress(at: destURL, tempURL: tempURL)

                    if entry.isVideo {
                        let summary = try await videoEngineInstance.upscaleVideo(
                            inputURL: entry.url,
                            outputURL: tempURL,
                            overwrite: true,
                            options: videoOpts,
                            onProgress: { progress in
                                Task { @MainActor in
                                    var stage = progress.stage
                                    if let pfps = progress.processingFPS, pfps > 0.05 {
                                        stage += String(format: " · %.1f fps", pfps)
                                        if let eta = progress.etaSeconds, eta >= 1.0 {
                                            stage += String(format: " · %.0fs left", eta)
                                        }
                                    }
                                    self.updateFinderProgress(progress.fraction)
                                    self.setPhase(.running(
                                        index: oneBased,
                                        total: total,
                                        filename: entry.displayName,
                                        stage: stage,
                                        fraction: progress.fraction
                                    ))
                                }
                            }
                        )
                        try finishFinderProgress(destURL: destURL, tempURL: tempURL)
                        outputs.append(destURL)
                        let fpsText = summary.frameGenUsed ? " · \(Int(summary.outputFPS.rounded())) fps" : ""
                        lastDetail = "\(summary.inputWidth)×\(summary.inputHeight) → \(summary.outputWidth)×\(summary.outputHeight)\(fpsText)"
                        coordinator.videoCapabilities = VideoCapabilities.status()
                    } else {
                        let loaded = try ImageIOHelper.load(from: entry.url)
                        let result = try await imageEngine.upscale(
                            loaded: loaded,
                            options: imageOpts,
                            onProgress: { progress in
                                Task { @MainActor in
                                    self.updateFinderProgress(progress.fraction)
                                    self.setPhase(.running(
                                        index: oneBased,
                                        total: total,
                                        filename: entry.displayName,
                                        stage: progress.stage,
                                        fraction: progress.fraction
                                    ))
                                }
                            }
                        )
                        try ImageIOHelper.save(
                            result.image,
                            to: tempURL,
                            format: result.resolvedFormat,
                            quality: imageOpts.quality,
                            originalMetadata: result.metadata,
                            preserveMetadata: imageOpts.preserveMetadata
                        )
                        try finishFinderProgress(destURL: destURL, tempURL: tempURL)
                        outputs.append(destURL)
                        lastDetail = "\(result.inputWidth)×\(result.inputHeight) → \(result.outputWidth)×\(result.outputHeight)"
                    }
                } catch is CancellationError {
                    abortFinderProgress()
                    break
                } catch {
                    abortFinderProgress()
                    setPhase(.failed("\(entry.displayName): \(error.localizedDescription)"))
                    activeTask = nil
                    return
                }
            }

            activeTask = nil

            if Task.isCancelled {
                return
            }

            let elapsed = CFAbsoluteTimeGetCurrent() - startTime
            let summaryText: String
            if outputs.count == 1, let only = outputs.first {
                summaryText = "\(only.lastPathComponent) · \(lastDetail)"
            } else {
                summaryText = "Saved \(outputs.count) files next to originals"
            }

            setPhase(.completed(outputs: outputs, summary: summaryText, elapsed: elapsed))
            QuickActionNotifier.shared.postCompletion(
                title: request.action == .frameGen ? "Frame Gen Complete" : "Upscale Complete",
                body: "\(summaryText) (\(String(format: "%.1fs", elapsed)))",
                outputURLs: outputs
            )

            // Auto-close cleanly after a short confirmation window so Finder stays uncluttered
            autoDismissTask = Task {
                try? await Task.sleep(for: .seconds(3.5))
                if !Task.isCancelled {
                    self.onDismiss?()
                }
            }
        }
    }

    func pauseAutoDismiss() {
        autoDismissTask?.cancel()
        autoDismissTask = nil
    }

    func revealOutputsInFinder() {
        guard case .completed(let outputs, _, _) = phase, !outputs.isEmpty else { return }
        pauseAutoDismiss()
        NSWorkspace.shared.activateFileViewerSelecting(outputs)
        onDismiss?()
    }

    func compareOutputsInApp() {
        guard case .completed(let outputs, _, _) = phase, !outputs.isEmpty else { return }
        pauseAutoDismiss()
        let toOpen = outputs.isEmpty ? entries.map(\.url) : outputs
        coordinator.openFilesInWorkspace(toOpen, preferredVideoScale: nil, autoStart: false)
        onDismiss?()
    }

    func cancel(dismissAfter: Bool = true) {
        autoDismissTask?.cancel()
        autoDismissTask = nil
        activeTask?.cancel()
        activeTask = nil
        abortFinderProgress()
        if dismissAfter {
            onDismiss?()
        }
    }

    // MARK: - Native Finder File NSProgress

    private func beginFinderProgress(at destURL: URL, tempURL: URL) throws {
        abortFinderProgress()
        let fm = FileManager.default
        if !fm.fileExists(atPath: destURL.path) {
            fm.createFile(atPath: destURL.path, contents: nil)
        }
        let progress = Progress(totalUnitCount: 1000)
        progress.kind = .file
        progress.fileOperationKind = .copying
        progress.fileURL = destURL
        progress.isCancellable = true
        progress.completedUnitCount = 15
        progress.cancellationHandler = { [weak self] in
            Task { @MainActor in
                self?.cancel(dismissAfter: true)
            }
        }
        progress.publish()

        activeFileProgress = progress
        activePlaceholderURL = destURL
        activeTempURL = tempURL
    }

    private func updateFinderProgress(_ fraction: Double) {
        guard let progress = activeFileProgress else { return }
        let units = Int64(min(990.0, max(15.0, fraction * 990.0)))
        if units > progress.completedUnitCount {
            progress.completedUnitCount = units
        }
    }

    private func finishFinderProgress(destURL: URL, tempURL: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: destURL.path) {
            _ = try fm.replaceItemAt(destURL, withItemAt: tempURL)
        } else {
            try fm.moveItem(at: tempURL, to: destURL)
        }
        activeFileProgress?.completedUnitCount = 1000
        activeFileProgress?.unpublish()
        activeFileProgress = nil
        activePlaceholderURL = nil
        activeTempURL = nil
    }

    private func abortFinderProgress() {
        activeFileProgress?.unpublish()
        activeFileProgress = nil
        let fm = FileManager.default
        if let temp = activeTempURL, fm.fileExists(atPath: temp.path) {
            try? fm.removeItem(at: temp)
        }
        if let placeholder = activePlaceholderURL, fm.fileExists(atPath: placeholder.path) {
            try? fm.removeItem(at: placeholder)
        }
        activePlaceholderURL = nil
        activeTempURL = nil
    }

    private func setPhase(_ newPhase: QuickActionPhase) {
        phase = newPhase
        onPhaseChanged?(newPhase)
    }

    // MARK: - Fast File Inspection

    private func inspectIncomingFiles(
        _ urls: [URL],
        action: QuickActionKind
    ) async -> (entries: [QuickActionMediaEntry], skipped: Int) {
        let fm = FileManager.default
        var candidateURLs: [URL] = []
        var skipped = 0

        for url in urls {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else {
                skipped += 1
                continue
            }
            if isDir.boolValue {
                if let children = try? fm.contentsOfDirectory(
                    at: url,
                    includingPropertiesForKeys: nil,
                    options: [.skipsHiddenFiles]
                ) {
                    for child in children.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                        if action.accepts(url: child) {
                            candidateURLs.append(child)
                        }
                    }
                }
            } else if action.accepts(url: url) {
                candidateURLs.append(url)
            } else {
                skipped += 1
            }
        }

        // Deduplicate preserving order
        var seen = Set<String>()
        let uniqueURLs = candidateURLs.filter { seen.insert($0.standardizedFileURL.path).inserted }

        var inspected: [QuickActionMediaEntry] = []
        for (idx, url) in uniqueURLs.enumerated() {
            if Task.isCancelled { break }
            if UpsclrInfo.isVideoURL(url) {
                if let meta = try? await VideoProbe.inspect(url: url) {
                    let thumb = meta.previewImage.map {
                        NSImage(cgImage: $0, size: NSSize(width: $0.width, height: $0.height))
                    }
                    inspected.append(QuickActionMediaEntry(
                        url: url,
                        displayName: url.lastPathComponent,
                        isVideo: true,
                        width: meta.width,
                        height: meta.height,
                        nominalFPS: meta.nominalFPS,
                        classification: meta.classification,
                        thumbnail: idx == 0 ? thumb : nil
                    ))
                } else {
                    skipped += 1
                }
            } else {
                if idx == 0 {
                    // Full classify for the first image so Auto preset badge is exact
                    if let loaded = try? ImageIOHelper.load(from: url) {
                        let cls = ImageClassifier.classify(loaded)
                        let thumb = makeFastThumbnail(url: url, maxPixelSize: 128)
                            ?? NSImage(cgImage: loaded.cgImage, size: NSSize(width: loaded.width, height: loaded.height))
                        inspected.append(QuickActionMediaEntry(
                            url: url,
                            displayName: url.lastPathComponent,
                            isVideo: false,
                            width: loaded.width,
                            height: loaded.height,
                            nominalFPS: nil,
                            classification: cls,
                            thumbnail: thumb
                        ))
                    } else {
                        skipped += 1
                    }
                } else if let dims = probeImageDimensions(url: url) {
                    inspected.append(QuickActionMediaEntry(
                        url: url,
                        displayName: url.lastPathComponent,
                        isVideo: false,
                        width: dims.width,
                        height: dims.height,
                        nominalFPS: nil,
                        classification: nil,
                        thumbnail: nil
                    ))
                } else {
                    skipped += 1
                }
            }
        }

        return (inspected, skipped)
    }

    private func probeImageDimensions(url: URL) -> (width: Int, height: Int)? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int
        else {
            return nil
        }
        return (w, h)
    }

    private func makeFastThumbnail(url: URL, maxPixelSize: Int) -> NSImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else {
            return nil
        }
        return NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
    }
}

// MARK: - Compact Native Quick Sheet View

struct QuickActionSheetView: View {
    @Bindable var session: QuickActionSession

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            headerRow

            switch session.phase {
            case .loading:
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Inspecting selected files…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
                .padding(.vertical, 8)

            case .configuring:
                configurationControls
                outputHintRow
                Divider()
                configuringFooter

            case .running(let index, let total, let filename, let stage, let fraction):
                runningView(index: index, total: total, filename: filename, stage: stage, fraction: fraction)

            case .completed(_, let summary, let elapsed):
                completedView(summary: summary, elapsed: elapsed)

            case .failed(let message):
                failedView(message: message)
            }
        }
        .padding(.horizontal, 18)
        .padding(.top, 10)
        .padding(.bottom, 16)
        .frame(width: 420)
        .fixedSize(horizontal: true, vertical: true)
        .onHover { hovering in
            if hovering, case .completed = session.phase {
                session.pauseAutoDismiss()
            }
        }
    }

    private var headerRow: some View {
        HStack(spacing: 12) {
            thumbnailBadge

            VStack(alignment: .leading, spacing: 2) {
                Text(session.headerTitle)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(session.headerSubtitle)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder
    private var thumbnailBadge: some View {
        ZStack(alignment: .bottomTrailing) {
            if let thumb = session.entries.first?.thumbnail {
                Image(nsImage: thumb)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 44, height: 44)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
                    )
            } else {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(0.08))
                    .frame(width: 44, height: 44)
                    .overlay {
                        Image(systemName: session.request.action.symbolName)
                            .font(.title3)
                            .foregroundStyle(.secondary)
                    }
            }

            if session.entries.count > 1 {
                Text("\(session.entries.count)")
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Color.accentColor, in: Capsule())
                    .offset(x: 4, y: 4)
            }
        }
    }

    @ViewBuilder
    private var configurationControls: some View {
        VStack(spacing: 10) {
            if session.isImageOnly {
                controlRow("Preset") {
                    presetPicker
                }
                controlRow("Scale") {
                    Picker("Scale", selection: $session.imageScale) {
                        Text("2×").tag(2)
                        Text("4×").tag(4)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 140)
                }
                controlRow("Format") {
                    Picker("Format", selection: $session.imageFormat) {
                        ForEach(OutputFormat.allCases, id: \.self) { fmt in
                            Text(fmt.displayName).tag(fmt)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 170, alignment: .trailing)
                }
            } else if session.isVideoOnly {
                controlRow("Scale") {
                    Picker("Scale", selection: $session.videoScale) {
                        Text("1× (Original)").tag(1)
                        Text("2×").tag(2)
                        Text("4×").tag(4)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 220)
                }
                controlRow("Frame Gen") {
                    Picker("Frame Gen", selection: $session.videoFPS) {
                        ForEach(FrameRateTarget.presets, id: \.self) { target in
                            Text(target.displayName).tag(target)
                        }
                    }
                    .labelsHidden()
                    .disabled(!session.videoCapabilities.frameRateConversionSupported)
                    .frame(width: 170, alignment: .trailing)
                }
                if session.videoScale > 1 {
                    controlRow("Preset") {
                        presetPicker
                    }
                }
                controlRow("Codec") {
                    Picker("Codec", selection: $session.videoCodec) {
                        ForEach(VideoCodec.allCases, id: \.self) { codec in
                            Text(codec.displayName).tag(codec)
                        }
                    }
                    .labelsHidden()
                    .frame(width: 170, alignment: .trailing)
                }
            } else {
                // Mixed batch (images + videos)
                controlRow("Preset") {
                    presetPicker
                }
                controlRow("Scale") {
                    Picker("Scale", selection: Binding(
                        get: { session.imageScale },
                        set: { newVal in
                            session.imageScale = newVal
                            session.videoScale = newVal
                        }
                    )) {
                        Text("2×").tag(2)
                        Text("4×").tag(4)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 140)
                }
                controlRow("Video FPS") {
                    Picker("Video FPS", selection: $session.videoFPS) {
                        ForEach(FrameRateTarget.presets, id: \.self) { target in
                            Text(target.displayName).tag(target)
                        }
                    }
                    .labelsHidden()
                    .disabled(!session.videoCapabilities.frameRateConversionSupported)
                    .frame(width: 170, alignment: .trailing)
                }
            }
        }
        .padding(12)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
    }

    private var presetPicker: some View {
        Menu {
            ForEach(UpscalePreset.allCases, id: \.self) { p in
                Button {
                    session.preset = p
                } label: {
                    HStack {
                        Text(p.displayName)
                        if session.preset == p {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        } label: {
            Text(session.autoPresetLabel)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .frame(width: 170)
    }

    private func controlRow<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        HStack {
            Text(label)
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer()
            content()
        }
    }

    private var outputHintRow: some View {
        HStack(spacing: 6) {
            Image(systemName: "folder")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(session.outputPreviewDescription)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 0)
        }
    }

    private var configuringFooter: some View {
        HStack(spacing: 8) {
            Button("Open in App") {
                session.openInFullApp()
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)

            Spacer()

            Button("Cancel") {
                session.cancel(dismissAfter: true)
            }
            .keyboardShortcut(.cancelAction)

            Button(session.primaryButtonTitle) {
                session.startProcessing()
            }
            .keyboardShortcut(.defaultAction)
            .upsclrGlassProminentButton()
            .disabled(!session.canRun)
        }
    }

    private func runningView(index: Int, total: Int, filename: String, stage: String, fraction: Double) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text(total > 1 ? "(\(index)/\(total)) \(filename)" : stage)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Text("\(Int((fraction * 100).rounded()))%")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }

                ProgressView(value: min(max(fraction, 0), 1))
                    .progressViewStyle(.linear)

                if total > 1 {
                    Text(stage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            HStack {
                Text("Progress also shown on file in Finder")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Spacer()
                Button("Cancel") {
                    session.cancel(dismissAfter: true)
                }
                .keyboardShortcut(.cancelAction)
            }
        }
    }

    private func completedView(summary: String, elapsed: Double) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                    .font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    Text(summary)
                        .font(.callout.weight(.medium))
                        .lineLimit(2)
                    Text(String(format: "Finished in %.1fs", elapsed))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
            }

            HStack(spacing: 8) {
                Button("Open in App") {
                    session.compareOutputsInApp()
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)

                Spacer()

                Button("Reveal in Finder") {
                    session.revealOutputsInFinder()
                }

                Button("Done") {
                    session.cancel(dismissAfter: true)
                }
                .keyboardShortcut(.defaultAction)
                .upsclrGlassProminentButton()
            }
        }
    }

    private func failedView(message: String) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.title3)
                Text(message)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                Button("Close") {
                    session.cancel(dismissAfter: true)
                }
                .keyboardShortcut(.cancelAction)
                .keyboardShortcut(.defaultAction)
            }
        }
    }
}

// MARK: - Native Floating Panel Controller

@MainActor
final class QuickActionPanelController: NSObject, NSWindowDelegate {
    private var panel: NSPanel?
    private var session: QuickActionSession?
    private var hostingController: NSHostingController<QuickActionSheetView>?
    private var shouldReturnFocusToFinderOnClose = false

    func present(
        request: QuickActionRequest,
        coordinator: WindowCoordinator,
        autoRun: Bool,
        returnFocusToFinderOnClose: Bool
    ) {
        // Replace any finished/idle previous quick panel
        closeCurrentPanel(returnFocus: false)

        self.shouldReturnFocusToFinderOnClose = returnFocusToFinderOnClose
        let session = QuickActionSession(request: request, coordinator: coordinator)
        self.session = session

        let rootView = QuickActionSheetView(session: session)
        let hosting = NSHostingController(rootView: rootView)
        hosting.sizingOptions = [.preferredContentSize]
        self.hostingController = hosting

        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 240),
            styleMask: [.titled, .closable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        panel.title = request.action.displayName
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.isReleasedWhenClosed = false
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.level = autoRun ? .normal : .floating
        panel.contentViewController = hosting
        panel.delegate = self

        positionPanelNearActiveScreen(panel)

        session.onDismiss = { [weak self] in
            self?.closeCurrentPanel(returnFocus: true)
        }
        session.onPhaseChanged = { [weak self, weak panel] phase in
            guard let panel else { return }
            switch phase {
            case .running:
                // Let the user keep working in Finder during longer encodes
                panel.level = .normal
            case .configuring:
                panel.level = .floating
            case .completed, .failed:
                panel.level = .floating
            case .loading:
                break
            }
            self?.hostingController?.view.layoutSubtreeIfNeeded()
        }

        self.panel = panel
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)

        session.prepare(autoRun: autoRun)
    }

    func closeCurrentPanel(returnFocus: Bool) {
        session?.onDismiss = nil
        session?.onPhaseChanged = nil
        session = nil

        if let panel {
            panel.delegate = nil
            panel.orderOut(nil)
            panel.close()
        }
        panel = nil
        hostingController = nil

        if returnFocus && shouldReturnFocusToFinderOnClose && WindowCoordinator.shared.sessions.isEmpty {
            NSApp.hide(nil)
        }
    }

    func windowWillClose(_ notification: Notification) {
        session?.cancel(dismissAfter: false)
        session?.onDismiss = nil
        session?.onPhaseChanged = nil
        session = nil
        panel?.delegate = nil
        panel = nil
        hostingController = nil

        if shouldReturnFocusToFinderOnClose && WindowCoordinator.shared.sessions.isEmpty {
            NSApp.hide(nil)
        }
    }

    private func positionPanelNearActiveScreen(_ panel: NSPanel) {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main
        guard let visible = screen?.visibleFrame else {
            panel.center()
            return
        }
        let size = panel.frame.size
        let x = visible.midX - size.width * 0.5
        let y = visible.minY + visible.height * 0.62 - size.height * 0.5
        panel.setFrameOrigin(NSPoint(
            x: max(visible.minX + 16, min(x, visible.maxX - size.width - 16)),
            y: max(visible.minY + 16, min(y, visible.maxY - size.height - 16))
        ))
    }
}

// MARK: - Native macOS Completion Notifications

@MainActor
final class QuickActionNotifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = QuickActionNotifier()

    private var hasAuthorized = false
    private var outputURLsByNotificationID: [String: [URL]] = [:]

    private var isBundledApp: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    func configure() {
        guard isBundledApp else { return }
        UNUserNotificationCenter.current().delegate = self
    }

    func postCompletion(title: String, body: String, outputURLs: [URL]) {
        guard isBundledApp else { return }
        UNUserNotificationCenter.current().delegate = self

        if hasAuthorized {
            deliverNotification(title: title, body: body, outputURLs: outputURLs)
            return
        }

        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
            Task { @MainActor in
                self.hasAuthorized = granted
                if granted {
                    self.deliverNotification(title: title, body: body, outputURLs: outputURLs)
                }
            }
        }
    }

    private func deliverNotification(title: String, body: String, outputURLs: [URL]) {
        let id = "upsclr-qa-\(UUID().uuidString)"
        outputURLsByNotificationID[id] = outputURLs
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let req = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let id = response.notification.request.identifier
        await MainActor.run {
            if let urls = self.outputURLsByNotificationID.removeValue(forKey: id), !urls.isEmpty {
                NSWorkspace.shared.activateFileViewerSelecting(urls)
            }
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        // Suppress banner if our floating panel is already active on screen; deliver if app is backgrounded
        await MainActor.run {
            NSApp.isActive ? [] : [.banner, .sound]
        }
    }
}
