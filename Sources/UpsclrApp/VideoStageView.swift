import AppKit
import AVFoundation
import CoreMedia
import Observation
import SwiftUI
import UpsclrCore

/// Synchronized dual-AVPlayer controller so Original and Upscaled videos play and scrub together cleanly.
@MainActor
@Observable
final class VideoPlaybackController {
    let originalPlayer = AVPlayer()
    let upscaledPlayer = AVPlayer()

    var isPlaying: Bool = false
    var currentTime: Double = 0
    var duration: Double = 0
    var hasUpscaledVideo: Bool = false

    private var loadedOriginalURL: URL?
    private var loadedUpscaledURL: URL?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?

    init() {
        originalPlayer.actionAtItemEnd = .pause
        upscaledPlayer.actionAtItemEnd = .pause
    }

    func load(originalURL: URL, upscaledURL: URL?, durationSeconds: Double) {
        if loadedOriginalURL != originalURL {
            pause()
            removeObservers()
            loadedOriginalURL = originalURL
            let item = AVPlayerItem(url: originalURL)
            originalPlayer.replaceCurrentItem(with: item)
            duration = max(durationSeconds, 0.01)
            currentTime = 0
            installObservers()
        } else if durationSeconds > 0 {
            duration = durationSeconds
        }

        if loadedUpscaledURL != upscaledURL {
            loadedUpscaledURL = upscaledURL
            if let upscaledURL {
                let upItem = AVPlayerItem(url: upscaledURL)
                upscaledPlayer.replaceCurrentItem(with: upItem)
                hasUpscaledVideo = true
                let t = CMTime(seconds: currentTime, preferredTimescale: 600)
                upscaledPlayer.seek(to: t, toleranceBefore: .zero, toleranceAfter: .zero)
                if isPlaying {
                    upscaledPlayer.play()
                }
            } else {
                upscaledPlayer.pause()
                upscaledPlayer.replaceCurrentItem(with: nil)
                hasUpscaledVideo = false
            }
        }

        updateAudioRouting(compareMode: .split)
    }

    func updateAudioRouting(compareMode: CompareMode) {
        if hasUpscaledVideo {
            switch compareMode {
            case .before:
                originalPlayer.isMuted = false
                upscaledPlayer.isMuted = true
            case .after, .split:
                originalPlayer.isMuted = true
                upscaledPlayer.isMuted = false
            }
        } else {
            originalPlayer.isMuted = false
            upscaledPlayer.isMuted = true
        }
    }

    func togglePlayPause() {
        if isPlaying {
            pause()
        } else {
            play()
        }
    }

    func play() {
        if duration > 0 && currentTime >= duration - 0.05 {
            seek(to: 0)
        }
        isPlaying = true
        originalPlayer.play()
        if hasUpscaledVideo {
            let syncTime = originalPlayer.currentTime()
            upscaledPlayer.seek(to: syncTime, toleranceBefore: .zero, toleranceAfter: .zero)
            upscaledPlayer.play()
        }
    }

    func pause() {
        isPlaying = false
        originalPlayer.pause()
        upscaledPlayer.pause()
    }

    func seek(to seconds: Double) {
        let clamped = min(max(seconds, 0), max(duration, 0))
        currentTime = clamped
        let target = CMTime(seconds: clamped, preferredTimescale: 600)
        originalPlayer.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        if hasUpscaledVideo {
            upscaledPlayer.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
        }
    }

    func tearDown() {
        pause()
        removeObservers()
        originalPlayer.replaceCurrentItem(with: nil)
        upscaledPlayer.replaceCurrentItem(with: nil)
        loadedOriginalURL = nil
        loadedUpscaledURL = nil
        hasUpscaledVideo = false
        currentTime = 0
        duration = 0
    }

    private func installObservers() {
        let interval = CMTime(seconds: 1.0 / 30.0, preferredTimescale: 600)
        timeObserver = originalPlayer.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor in
                guard let self else { return }
                let secs = CMTimeGetSeconds(time)
                if secs.isFinite && secs >= 0 {
                    self.currentTime = secs
                    // Keep dual players tightly locked during playback
                    if self.isPlaying && self.hasUpscaledVideo {
                        let upSecs = CMTimeGetSeconds(self.upscaledPlayer.currentTime())
                        if upSecs.isFinite && abs(upSecs - secs) > 0.08 {
                            self.upscaledPlayer.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
                        }
                    }
                }
            }
        }

        if let currentItem = originalPlayer.currentItem {
            endObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: currentItem,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.pause()
                }
            }
        }
    }

    private func removeObservers() {
        if let obs = timeObserver {
            originalPlayer.removeTimeObserver(obs)
            timeObserver = nil
        }
        if let obs = endObserver {
            NotificationCenter.default.removeObserver(obs)
            endObserver = nil
        }
    }
}

/// Chrome-free hardware-accelerated AVPlayerLayer host for smooth 60/120fps playback and split masking.
struct VideoLayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> PlayerLayerHostView {
        let view = PlayerLayerHostView()
        view.playerLayer.player = player
        return view
    }

    func updateNSView(_ nsView: PlayerLayerHostView, context: Context) {
        if nsView.playerLayer.player !== player {
            nsView.playerLayer.player = player
        }
    }
}

final class PlayerLayerHostView: NSView {
    let playerLayer = AVPlayerLayer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        playerLayer.videoGravity = .resizeAspectFill
        playerLayer.backgroundColor = NSColor.black.cgColor
        layer?.addSublayer(playerLayer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) not supported")
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        playerLayer.frame = bounds
        CATransaction.commit()
    }
}

struct VideoStageView: View {
    @Bindable var state: DocumentState
    let item: UpscaleItem
    let metadata: VideoMetadata

    var body: some View {
        GeometryReader { geo in
            let viewport = geo.size
            let displaySize = computeVideoDisplaySize(in: viewport)

            ZStack {
                videoContent(displaySize: displaySize)
                    .frame(width: displaySize.width, height: displaySize.height)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .shadow(color: .black.opacity(0.22), radius: 16, y: 5)

                // Top Split Compare labels when comparing full upscaled video or single-frame preview
                if hasComparison && state.compareMode == .split {
                    VStack {
                        HStack {
                            Text("Original \(String(metadata.width))×\(String(metadata.height)) · \(formatFPS(metadata.nominalFPS))")
                                .font(.caption.weight(.medium).monospacedDigit())
                                .foregroundStyle(.primary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .upsclrGlassCapsule()

                            Spacer()

                            Text(afterBadgeLabel)
                                .font(.caption.weight(.medium).monospacedDigit())
                                .foregroundStyle(.primary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .upsclrGlassCapsule()
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 12)
                        Spacer()
                    }
                    .allowsHitTesting(false)
                }

                // Bottom floating Liquid Glass transport + compare + progress HUD
                VStack(spacing: 10) {
                    Spacer()

                    if state.items.count > 1 {
                        BatchFilmstripView(state: state)
                    }

                    videoBottomHUD
                        .padding(.bottom, 14)
                }
            }
            .frame(width: viewport.width, height: viewport.height)
        }
        .onAppear {
            syncPlayer()
        }
        .onChange(of: item.id) { _, _ in
            syncPlayer()
        }
        .onChange(of: item.upscaledVideoURL) { _, _ in
            syncPlayer()
        }
        .onChange(of: state.compareMode) { _, mode in
            state.videoPlayer.updateAudioRouting(compareMode: mode)
        }
    }

    private var hasComparison: Bool {
        item.upscaledVideoURL != nil || (item.videoPreviewUpscaledNSImage != nil && !state.videoPlayer.isPlaying)
    }

    private var afterBadgeLabel: String {
        if let res = item.videoResult {
            let fps = res.frameGenUsed ? " · \(formatFPS(res.outputFPS))" : ""
            return "Upscaled \(String(res.outputWidth))×\(String(res.outputHeight))\(fps)"
        }
        let target = state.predictedOutputSize(for: item)
        if let engineLabel = item.videoPreviewEngineLabel {
            return "Preview \(String(target.width))×\(String(target.height)) · \(engineLabel)"
        }
        return "Preview \(String(target.width))×\(String(target.height))"
    }

    @ViewBuilder
    private func videoContent(displaySize: CGSize) -> some View {
        // If user generated a single-frame preview and video is paused (before full render), show interactive still split!
        if item.upscaledVideoURL == nil,
           !state.videoPlayer.isPlaying,
           let beforeNS = item.videoPreviewOriginalNSImage,
           let afterNS = item.videoPreviewUpscaledNSImage
        {
            splitStage(
                displaySize: displaySize,
                before: Image(nsImage: beforeNS)
                    .resizable()
                    .interpolation(.none)
                    .aspectRatio(contentMode: .fill)
                    .frame(width: displaySize.width, height: displaySize.height),
                after: Image(nsImage: afterNS)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: .fill)
                    .frame(width: displaySize.width, height: displaySize.height)
            )
        } else if item.upscaledVideoURL != nil {
            splitStage(
                displaySize: displaySize,
                before: VideoLayerView(player: state.videoPlayer.originalPlayer)
                    .frame(width: displaySize.width, height: displaySize.height),
                after: VideoLayerView(player: state.videoPlayer.upscaledPlayer)
                    .frame(width: displaySize.width, height: displaySize.height)
            )
        } else {
            VideoLayerView(player: state.videoPlayer.originalPlayer)
                .frame(width: displaySize.width, height: displaySize.height)
                .contentShape(Rectangle())
                .onTapGesture {
                    state.toggleVideoPlayPause()
                }
        }
    }

    @ViewBuilder
    private func splitStage<Before: View, After: View>(
        displaySize: CGSize,
        before: Before,
        after: After
    ) -> some View {
        switch state.compareMode {
        case .before:
            before
        case .after:
            after
        case .split:
            ZStack(alignment: .leading) {
                after

                before
                    .mask(alignment: .leading) {
                        Rectangle()
                            .frame(width: max(0, displaySize.width * state.splitPosition))
                    }

                let dividerX = displaySize.width * state.splitPosition
                ZStack {
                    Rectangle()
                        .fill(Color.white.opacity(0.9))
                        .frame(width: 1.5)
                        .shadow(color: .black.opacity(0.55), radius: 2)

                    ZStack {
                        Circle()
                            .fill(Color.clear)
                            .frame(width: 30, height: 30)
                            .upsclrGlassCircle(interactive: true)
                            .overlay(
                                Circle()
                                    .strokeBorder(Color.white.opacity(0.55), lineWidth: 1)
                            )
                            .shadow(color: .black.opacity(0.32), radius: 6, y: 2)

                        Image(systemName: "chevron.left.chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.primary)
                    }
                }
                .frame(width: 36, height: displaySize.height)
                .contentShape(Rectangle())
                .offset(x: dividerX - 18)
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .named("videoSplit"))
                        .onChanged { value in
                            state.splitPosition = min(max(value.location.x / max(displaySize.width, 1), 0.02), 0.98)
                        }
                )
                .onHover { hovering in
                    if hovering {
                        NSCursor.resizeLeftRight.push()
                    } else {
                        NSCursor.pop()
                    }
                }
            }
            .coordinateSpace(name: "videoSplit")
        }
    }

    private var videoBottomHUD: some View {
        UpsclrGlassContainer(spacing: 10) {
            HStack(spacing: 10) {
                // Play/Pause + Scrubber capsule
                HStack(spacing: 8) {
                    Button {
                        state.toggleVideoPlayPause()
                    } label: {
                        Image(systemName: state.videoPlayer.isPlaying ? "pause.fill" : "play.fill")
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(.borderless)
                    .help("Play or pause (Space)")

                    Text(formatTimecode(state.videoPlayer.currentTime))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.primary)
                        .frame(minWidth: 34, alignment: .trailing)

                    Slider(
                        value: Binding(
                            get: { state.videoPlayer.currentTime },
                            set: { newVal in
                                item.clearVideoFramePreview()
                                state.videoPlayer.seek(to: newVal)
                            }
                        ),
                        in: 0...max(state.videoPlayer.duration, 0.01)
                    )
                    .frame(width: 148)
                    .controlSize(.small)

                    Text(formatTimecode(state.videoPlayer.duration))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(minWidth: 34, alignment: .leading)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .upsclrGlassCapsule()

                // Compare mode capsule when upscaled video or frame preview exists
                if hasComparison {
                    Picker("Compare Mode", selection: $state.compareMode) {
                        ForEach(CompareMode.allCases, id: \.self) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 164)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 4)
                    .upsclrGlassCapsule()
                }

                // Frame preview / Live render progress / Result capsule
                if case let .running(stage, fraction) = item.status {
                    HStack(spacing: 10) {
                        ProgressView(value: fraction, total: 1.0)
                            .progressViewStyle(.linear)
                            .frame(width: 96)
                        Text(stage)
                            .font(.caption.monospacedDigit())
                            .lineLimit(1)
                        Button {
                            state.cancelActiveTask()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption2.weight(.semibold))
                        }
                        .buttonStyle(.borderless)
                        .help("Cancel (⌘.)")
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .upsclrGlassCapsule()
                } else if let summary = item.videoResult {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                            .font(.caption)
                        let fpsStr = summary.frameGenUsed
                            ? " · \(formatFPS(summary.outputFPS))"
                            : ""
                        Text(String(format: "%.2fs · %@%@", summary.elapsedSeconds, summary.engineUsed == "apple-vt-sr" ? "Apple SR" : (summary.engineUsed == "passthrough" ? "Frame Gen" : "Core ML"), fpsStr))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.primary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .upsclrGlassCapsule()
                } else {
                    Button {
                        state.previewCurrentVideoFrame()
                    } label: {
                        HStack(spacing: 5) {
                            if state.isPreviewingVideoFrame {
                                ProgressView()
                                    .controlSize(.mini)
                            } else {
                                Image(systemName: "eye")
                                    .font(.caption)
                            }
                            Text(item.videoPreviewUpscaledNSImage != nil ? "Refresh Preview" : "Preview Frame")
                                .font(.caption.weight(.medium))
                        }
                    }
                    .buttonStyle(.borderless)
                    .disabled(state.isPreviewingVideoFrame || state.isRunning)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .upsclrGlassCapsule(interactive: true)
                    .help("Upscale the current frame to inspect sharpness before rendering the full video")
                }
            }
        }
    }

    private func syncPlayer() {
        state.videoPlayer.load(
            originalURL: metadata.url,
            upscaledURL: item.upscaledVideoURL,
            durationSeconds: metadata.durationSeconds
        )
        state.videoPlayer.updateAudioRouting(compareMode: state.compareMode)
    }

    private func computeVideoDisplaySize(in viewport: CGSize) -> CGSize {
        let baseW = CGFloat(metadata.width)
        let baseH = CGFloat(metadata.height)
        guard baseW > 0, baseH > 0 else { return .zero }
        let bottomReserve: CGFloat = state.items.count > 1 ? 166 : 96
        let padW = max(160, viewport.width - 48)
        let padH = max(140, viewport.height - bottomReserve)
        let ratio = min(padW / baseW, padH / baseH)
        return CGSize(width: baseW * ratio, height: baseH * ratio)
    }

    private func formatTimecode(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded(.down)))
        let mins = total / 60
        let secs = total % 60
        return String(format: "%d:%02d", mins, secs)
    }

    private func formatFPS(_ fps: Double) -> String {
        if abs(fps.rounded() - fps) < 0.05 {
            return "\(Int(fps.rounded())) fps"
        }
        return String(format: "%.2f fps", fps)
    }
}
