import AppKit
import SwiftUI
import UniformTypeIdentifiers
import UpsclrCore

struct CompareCanvasView: View {
    @Bindable var state: DocumentState

    var body: some View {
        ZStack {
            Color(nsColor: .underPageBackgroundColor)
                .ignoresSafeArea(.container, edges: .top)

            // AppKit event bridge for trackpad scroll-pan, pinch-zoom, Spacebar peek, and tab focus
            CanvasInteractionBridge(state: state)
                .allowsHitTesting(false)

            if let item = state.selectedItem {
                if let videoMeta = item.videoMetadata {
                    VideoStageView(state: state, item: item, metadata: videoMeta)
                } else {
                    loadedStage(for: item)
                }
            } else {
                emptyStage
            }

            // Subtle drop highlight around window edge when dragging images over the canvas
            if state.isDropTargeted {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                    .background(
                        Color.accentColor.opacity(0.06)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    )
                    .padding(12)
                    .allowsHitTesting(false)
            }

            // Transient Liquid Glass toast (auto-dismissing status / save confirmation)
            if let message = state.toastMessage {
                VStack {
                    toastCapsule(message: message, isError: state.toastIsError)
                        .padding(.top, 12)
                    Spacer()
                }
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $state.isDropTargeted) { providers in
            handleDrop(providers: providers)
        }
    }

    // MARK: - Empty State (calm, native, zero web upload box)

    private var emptyStage: some View {
        VStack(spacing: 18) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 44, weight: .ultraLight))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)

            VStack(spacing: 6) {
                Text("Drop an image or video to upscale")
                    .font(.title2.weight(.medium))
                Text("Offline Core ML and VideoToolbox on Apple Silicon, with optical-flow frame generation.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            UpsclrGlassContainer(spacing: 10) {
                HStack(spacing: 10) {
                    Button("Open…") {
                        state.presentOpenPanel()
                    }
                    .upsclrGlassProminentButton()
                    .controlSize(.large)

                    Button("Paste") {
                        state.pasteFromClipboard()
                    }
                    .upsclrGlassButton()
                    .controlSize(.large)
                }
            }
            .padding(.top, 2)

            Text("⌘O Open  ·  ⌘V Paste  ·  ⌘T New Tab")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .padding(.top, 4)
        }
        .padding(32)
        .frame(maxWidth: 420)
    }

    // MARK: - Loaded Stage

    private func loadedStage(for item: UpscaleItem) -> some View {
        GeometryReader { geo in
            let viewport = geo.size
            let displaySize = computeDisplaySize(for: item, in: viewport)

            ZStack {
                // Centered image canvas
                ZStack {
                    if item.hasAlpha {
                        CheckerboardBackdrop()
                            .frame(width: displaySize.width, height: displaySize.height)
                    }

                    imageLayer(item: item, displaySize: displaySize)
                        .frame(width: displaySize.width, height: displaySize.height)
                        .clipped()
                        .shadow(color: .black.opacity(0.20), radius: 16, y: 5)
                }
                .offset(state.panOffset)
                .onTapGesture(count: 2) {
                    state.toggleFitAndActualSize()
                }
                .gesture(
                    DragGesture()
                        .onChanged { value in
                            if state.dragStartOffset == nil {
                                state.dragStartOffset = state.panOffset
                            }
                            let base = state.dragStartOffset ?? .zero
                            state.panOffset = CGSize(
                                width: base.width + value.translation.width,
                                height: base.height + value.translation.height
                            )
                        }
                        .onEnded { _ in
                            state.dragStartOffset = nil
                        }
                )

                // Peeking Original indicator while Spacebar is held
                if state.isPeekingOriginal {
                    VStack {
                        Text("Original · release Space")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .upsclrGlassCapsule()
                            .padding(.top, 14)
                        Spacer()
                    }
                    .allowsHitTesting(false)
                    .transition(.opacity)
                } else if item.upscaledNSImage != nil && state.compareMode == .split {
                    VStack {
                        HStack {
                            Text("Original")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.primary)
                                .padding(.horizontal, 10)
                                .padding(.vertical, 4)
                                .upsclrGlassCapsule()

                            Spacer()

                            Text("Upscaled \(String(item.upscaledResult?.outputWidth ?? 0))×\(String(item.upscaledResult?.outputHeight ?? 0))")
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

                // Bottom floating Liquid Glass HUD + optional batch filmstrip
                VStack(spacing: 10) {
                    Spacer()

                    if state.items.count > 1 {
                        BatchFilmstripView(state: state)
                    }

                    floatingBottomHUD(for: item)
                        .padding(.bottom, 14)
                }
            }
            .frame(width: viewport.width, height: viewport.height)
        }
    }

    @ViewBuilder
    private func imageLayer(item: UpscaleItem, displaySize: CGSize) -> some View {
        let beforeView = Image(nsImage: item.originalNSImage)
            .resizable()
            .interpolation(.none)
            .aspectRatio(contentMode: .fill)
            .frame(width: displaySize.width, height: displaySize.height)

        if state.isPeekingOriginal {
            beforeView
        } else if let afterNS = item.upscaledNSImage {
            let afterView = Image(nsImage: afterNS)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fill)
                .frame(width: displaySize.width, height: displaySize.height)

            switch state.compareMode {
            case .before:
                beforeView
            case .after:
                afterView
            case .split:
                ZStack(alignment: .leading) {
                    afterView

                    beforeView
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
                        DragGesture(minimumDistance: 0, coordinateSpace: .named("compareSplit"))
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
                .coordinateSpace(name: "compareSplit")
            }
        } else {
            beforeView
        }
    }

    // MARK: - Floating Liquid Glass Bottom HUD

    private func floatingBottomHUD(for item: UpscaleItem) -> some View {
        UpsclrGlassContainer(spacing: 10) {
            HStack(spacing: 10) {
                if item.upscaledNSImage != nil {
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

                // Zoom controls capsule
                HStack(spacing: 4) {
                    Button {
                        state.stepZoom(by: 0.8)
                    } label: {
                        Image(systemName: "minus")
                            .frame(width: 24, height: 22)
                    }
                    .buttonStyle(.borderless)
                    .help("Zoom Out (⌘-)")

                    Menu {
                        Button("Zoom to Fit (⌘0)") { state.resetZoomToFit() }
                        Divider()
                        Button("50%") { state.setZoom(0.5) }
                        Button("100% Actual Size (⌘1)") { state.setZoom(1.0) }
                        Button("200% (⌘2)") { state.setZoom(2.0) }
                        Button("400%") { state.setZoom(4.0) }
                    } label: {
                        Text(state.isFitMode ? "Fit" : "\(Int((state.zoomScale * 100).rounded()))%")
                            .font(.caption.weight(.medium).monospacedDigit())
                            .frame(minWidth: 44)
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .help("Choose zoom level (double-click image to toggle Fit / 100%)")

                    Button {
                        state.stepZoom(by: 1.25)
                    } label: {
                        Image(systemName: "plus")
                            .frame(width: 24, height: 22)
                    }
                    .buttonStyle(.borderless)
                    .help("Zoom In (⌘+)")
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .upsclrGlassCapsule()

                // Live status or result capsule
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
                } else if let result = item.upscaledResult {
                    HStack(spacing: 6) {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                            .font(.caption)
                        Text(String(format: "%.2fs · %@ · Hold Space for original", result.elapsedSeconds, result.resolvedPreset.displayName))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.primary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .upsclrGlassCapsule()
                }
            }
        }
    }

    private func toastCapsule(message: String, isError: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(isError ? .orange : .green)
                .font(.caption)
            Text(message)
                .font(.caption.weight(.medium))
                .lineLimit(1)
            if !isError, state.lastSavedURL != nil, message.hasPrefix("Saved") || message.hasPrefix("Exported") {
                Button("Reveal") {
                    state.revealLastSavedInFinder()
                }
                .buttonStyle(.link)
                .font(.caption)
            }
            if isError {
                Button {
                    state.toastMessage = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption2)
                }
                .buttonStyle(.borderless)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .upsclrGlassCapsule()
    }

    // MARK: - Helpers

    private func computeDisplaySize(for item: UpscaleItem, in viewport: CGSize) -> CGSize {
        let baseW = CGFloat(item.upscaledResult?.outputWidth ?? item.width)
        let baseH = CGFloat(item.upscaledResult?.outputHeight ?? item.height)
        guard baseW > 0, baseH > 0 else { return .zero }

        let bottomReserve: CGFloat = state.items.count > 1 ? 166 : 96
        let padW = max(120, viewport.width - 48)
        let padH = max(120, viewport.height - bottomReserve)

        if state.isFitMode {
            let ratio = min(padW / baseW, padH / baseH)
            return CGSize(width: baseW * ratio, height: baseH * ratio)
        } else {
            let backingScale = NSScreen.main?.backingScaleFactor ?? 2.0
            let ptW = baseW / backingScale
            let ptH = baseH / backingScale
            return CGSize(width: ptW * state.zoomScale, height: ptH * state.zoomScale)
        }
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        var foundAny = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                foundAny = true
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    let url: URL? = if let data = item as? Data {
                        URL(dataRepresentation: data, relativeTo: nil)
                    } else {
                        item as? URL
                    }
                    if let url {
                        Task { @MainActor in
                            state.openFiles([url])
                        }
                    }
                }
            }
        }
        return foundAny
    }
}

struct BatchFilmstripView: View {
    @Bindable var state: DocumentState

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(state.items) { item in
                    let isSelected = state.selectedItem?.id == item.id
                    VStack(spacing: 3) {
                        ZStack(alignment: .topTrailing) {
                            Image(nsImage: item.upscaledNSImage ?? item.originalNSImage)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(width: 68, height: 46)
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                            if item.isVideo {
                                VStack {
                                    Spacer()
                                    HStack {
                                        Image(systemName: "film")
                                            .font(.system(size: 9, weight: .semibold))
                                            .foregroundStyle(.white)
                                            .padding(3)
                                            .background(.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 4))
                                        Spacer()
                                    }
                                }
                                .frame(width: 68, height: 46)
                                .padding(2)
                            }

                            batchStatusBadge(for: item)
                                .padding(3)
                        }
                        Text(item.displayName)
                            .font(.caption2)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(width: 68)
                    }
                    .padding(4)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(isSelected ? Color.accentColor.opacity(0.18) : Color.clear)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(isSelected ? Color.accentColor : Color.clear, lineWidth: 1.5)
                    )
                    .contentShape(Rectangle())
                    .onTapGesture {
                        state.selectedItemID = item.id
                        state.resetZoomToFit()
                    }
                    .contextMenu {
                        Button("Remove") { state.removeItem(item) }
                            .disabled(state.isRunning)
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
        }
        .frame(maxWidth: 560)
        .upsclrGlassRoundedRect(radius: 14)
    }

    @ViewBuilder
    private func batchStatusBadge(for item: UpscaleItem) -> some View {
        switch item.status {
        case .idle:
            EmptyView()
        case .running:
            ProgressView()
                .controlSize(.mini)
                .padding(3)
                .background(.regularMaterial, in: Circle())
        case .done:
            Image(systemName: "checkmark.circle.fill")
                .font(.caption2)
                .foregroundStyle(.green)
                .background(Color.white.clipShape(Circle()))
        case .failed:
            Image(systemName: "exclamationmark.circle.fill")
                .font(.caption2)
                .foregroundStyle(.red)
                .background(Color.white.clipShape(Circle()))
        }
    }
}

private struct CheckerboardBackdrop: View {
    let tileSize: CGFloat = 10

    var body: some View {
        Canvas { ctx, size in
            let cols = Int(ceil(size.width / tileSize))
            let rows = Int(ceil(size.height / tileSize))
            let light = Color(white: 0.86)
            let dark = Color(white: 0.74)
            for row in 0..<rows {
                for col in 0..<cols {
                    let rect = CGRect(
                        x: CGFloat(col) * tileSize,
                        y: CGFloat(row) * tileSize,
                        width: tileSize,
                        height: tileSize
                    )
                    ctx.fill(Path(rect), with: .color((row + col).isMultiple(of: 2) ? light : dark))
                }
            }
        }
    }
}
