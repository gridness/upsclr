import SwiftUI
import UpsclrCore

struct MainWorkspaceView: View {
    @Bindable var state: DocumentState

    var body: some View {
        CompareCanvasView(state: state)
            .inspector(isPresented: $state.isInspectorPresented) {
                InspectorView(state: state)
                    .inspectorColumnWidth(min: 256, ideal: 280, max: 324)
            }
            .navigationTitle(state.windowTitle)
            .navigationSubtitle(state.windowSubtitle)
            .toolbar {
                ToolbarItemGroup(placement: .navigation) {
                    Button {
                        state.presentOpenPanel()
                    } label: {
                        Label("Add Media", systemImage: "plus")
                    }
                    .help("Open images, videos, or folders (⌘O)")

                    if !state.items.isEmpty {
                        Button {
                            state.clearAll()
                        } label: {
                            Label("Clear", systemImage: "xmark.circle")
                        }
                        .disabled(state.isRunning)
                        .help("Clear loaded items")
                    }
                }

                if let selected = state.selectedItem {
                    ToolbarItemGroup(placement: .principal) {
                        presetMenu
                            .disabled(state.isRunning || (selected.isVideo && state.videoScale == 1))

                        if selected.isVideo {
                            Picker("Scale", selection: $state.videoScale) {
                                Text("1×").tag(1)
                                Text("2×").tag(2)
                                Text("4×").tag(4)
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .fixedSize()
                            .disabled(state.explicitModelID != nil || state.isRunning)
                            .help("Video resolution scale (1× for frame generation only)")
                            .onChange(of: state.videoScale) { _, newScale in
                                if newScale == 2 || newScale == 4 {
                                    state.config.scale = newScale
                                    state.persistConfig()
                                }
                            }

                            fpsMenu
                                .disabled(state.isRunning || !state.videoCapabilities.frameRateConversionSupported)
                        } else {
                            Picker("Scale", selection: $state.config.scale) {
                                Text("2×").tag(2)
                                Text("4×").tag(4)
                            }
                            .pickerStyle(.segmented)
                            .labelsHidden()
                            .fixedSize()
                            .disabled(state.explicitModelID != nil || state.isRunning)
                            .help("Output scale factor")
                            .onChange(of: state.config.scale) { _, newScale in
                                state.videoScale = newScale
                                state.persistConfig()
                            }
                        }
                    }
                }

                ToolbarItemGroup(placement: .primaryAction) {
                    if let selected = state.selectedItem {
                        if state.isRunning {
                            Button {
                                state.cancelActiveTask()
                            } label: {
                                Label("Stop", systemImage: "stop.fill")
                                    .labelStyle(.titleAndIcon)
                            }
                            .help("Cancel processing (⌘.)")
                        } else {
                            Button {
                                if state.items.count > 1 {
                                    state.upscaleAll()
                                } else {
                                    state.upscaleSelected()
                                }
                            } label: {
                                Label(
                                    primaryActionTitle(for: selected),
                                    systemImage: "wand.and.stars"
                                )
                                .labelStyle(.titleAndIcon)
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(isPrimaryActionDisabled(for: selected))
                            .help("Run upscaling and frame generation (⌘↩)")
                        }
                    }

                    if state.selectedItem?.upscaledResult != nil {
                        Button {
                            state.copySelectedToClipboard()
                        } label: {
                            Label("Copy", systemImage: "doc.on.doc")
                        }
                        .help("Copy upscaled image (⇧⌘C)")
                    }

                    if state.selectedItem?.isCompleted == true {
                        Button {
                            if state.completedCount > 1 {
                                state.exportAll()
                            } else {
                                state.saveSelected()
                            }
                        } label: {
                            Label(
                                state.completedCount > 1 ? "Export All" : "Save",
                                systemImage: "square.and.arrow.down"
                            )
                        }
                        .help(state.completedCount > 1 ? "Export all processed items (⇧⌘S)" : "Save processed output (⌘S)")
                    }

                    Button {
                        state.toggleInspector()
                    } label: {
                        Label("Inspector", systemImage: "sidebar.trailing")
                    }
                    .help("Show or hide Inspector (⌘I)")
                }
            }
    }

    private func primaryActionTitle(for selected: UpscaleItem) -> String {
        if state.items.count > 1 {
            return "Process All"
        }
        if selected.isVideo && state.videoScale == 1 {
            return "Generate FPS"
        }
        return "Upscale"
    }

    private func isPrimaryActionDisabled(for selected: UpscaleItem) -> Bool {
        if selected.isVideo {
            return !state.canRunSelectedVideo()
        }
        return state.availableModels.isEmpty
    }

    private var fpsMenu: some View {
        Menu {
            ForEach(FrameRateTarget.presets, id: \.self) { target in
                Button {
                    state.config.videoFPS = target
                    state.persistConfig()
                } label: {
                    HStack {
                        Text(target.displayName)
                        if state.config.videoFPS == target {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "film.stack")
                    .imageScale(.small)
                Text(fpsToolbarLabel)
                    .monospacedDigit()
            }
        }
        .help("VideoToolbox optical-flow frame generation")
    }

    private var fpsToolbarLabel: String {
        switch state.config.videoFPS {
        case .source: return "FPS · Off"
        case .multiplier(let f): return "\(Int(f.rounded()))× FPS"
        case .fixed(let fps): return "\(Int(fps.rounded())) fps"
        }
    }

    private var presetMenu: some View {
        Menu {
            ForEach(UpscalePreset.allCases, id: \.self) { preset in
                Button {
                    state.explicitModelID = nil
                    state.config.preset = preset
                    state.persistConfig()
                } label: {
                    HStack {
                        Label(preset.displayName, systemImage: symbol(for: preset))
                        if state.explicitModelID == nil && state.config.preset == preset {
                            Image(systemName: "checkmark")
                        }
                    }
                }
            }

            if !state.availableModels.isEmpty {
                Divider()
                Menu("Specific Model") {
                    ForEach(state.availableModels) { model in
                        Button {
                            state.explicitModelID = model.id
                        } label: {
                            HStack {
                                Text("\(model.displayName) (\(model.scale)×)")
                                if state.explicitModelID == model.id {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: activePresetSymbol)
                    .imageScale(.small)
                Text(activePresetToolbarLabel)
            }
        }
        .help("Select upscaling preset or Auto detection")
    }

    private var activePresetToolbarLabel: String {
        if let explicitID = state.explicitModelID,
           let m = state.availableModels.first(where: { $0.id == explicitID })
        {
            return m.displayName
        }
        if state.config.preset == .auto, let item = state.selectedItem {
            if item.isVideo,
               state.config.videoEngine != .coreml,
               item.classification.recommendedPreset != .art,
               state.videoCapabilities.appleSuperResolutionSupported,
               item.width <= 1920, item.height <= 1080
            {
                return "Auto · Apple SR"
            }
            return "Auto · \(item.classification.recommendedPreset.displayName)"
        }
        return state.config.preset.displayName
    }

    private var activePresetSymbol: String {
        if state.explicitModelID != nil { return "cpu" }
        return symbol(for: state.config.preset)
    }

    private func symbol(for preset: UpscalePreset) -> String {
        switch preset {
        case .auto: return "sparkles"
        case .universal: return "square.grid.2x2"
        case .photo: return "camera"
        case .art: return "paintbrush.pointed"
        }
    }
}
