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
                        Label("Add Images", systemImage: "plus")
                    }
                    .help("Open images or folders (⌘O)")

                    if !state.items.isEmpty {
                        Button {
                            state.clearAll()
                        } label: {
                            Label("Clear", systemImage: "xmark.circle")
                        }
                        .disabled(state.isRunning)
                        .help("Clear loaded images")
                    }
                }

                if state.selectedItem != nil {
                    ToolbarItemGroup(placement: .principal) {
                        presetMenu
                            .disabled(state.isRunning)

                        Picker("Scale", selection: $state.config.scale) {
                            Text("2×").tag(2)
                            Text("4×").tag(4)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                        .fixedSize()
                        .disabled(state.explicitModelID != nil || state.isRunning)
                        .help("Output scale factor")
                        .onChange(of: state.config.scale) { _, _ in
                            state.persistConfig()
                        }
                    }
                }

                ToolbarItemGroup(placement: .primaryAction) {
                    if state.selectedItem != nil {
                        if state.isRunning {
                            Button {
                                state.cancelActiveTask()
                            } label: {
                                Label("Stop", systemImage: "stop.fill")
                                    .labelStyle(.titleAndIcon)
                            }
                            .help("Cancel upscaling (⌘.)")
                        } else {
                            Button {
                                if state.items.count > 1 {
                                    state.upscaleAll()
                                } else {
                                    state.upscaleSelected()
                                }
                            } label: {
                                Label(
                                    state.items.count > 1 ? "Upscale All" : "Upscale",
                                    systemImage: "wand.and.stars"
                                )
                                .labelStyle(.titleAndIcon)
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(state.availableModels.isEmpty)
                            .help("Run offline Core ML upscaling (⌘↩)")
                        }
                    }

                    if state.selectedItem?.upscaledResult != nil {
                        Button {
                            state.copySelectedToClipboard()
                        } label: {
                            Label("Copy", systemImage: "doc.on.doc")
                        }
                        .help("Copy upscaled image (⇧⌘C)")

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
                        .help(state.completedCount > 1 ? "Export all upscaled images (⇧⌘S)" : "Save upscaled image (⌘S)")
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
