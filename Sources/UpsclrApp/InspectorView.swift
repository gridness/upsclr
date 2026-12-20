import SwiftUI
import UpsclrCore

struct InspectorView: View {
    @Bindable var state: DocumentState

    var body: some View {
        Form {
            if let item = state.selectedItem {
                imageSection(for: item)
            }

            upscalingSection
            exportSection
            engineSection
        }
        .formStyle(.grouped)
        .controlSize(.small)
    }

    private func imageSection(for item: UpscaleItem) -> some View {
        let target = state.predictedOutputSize(for: item)
        return Section("Image") {
            LabeledContent("Original") {
                Text("\(String(item.loaded.width)) × \(String(item.loaded.height))")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            LabeledContent("Target") {
                Text("\(String(target.width)) × \(String(target.height))")
                    .monospacedDigit()
                    .fontWeight(.medium)
            }

            LabeledContent("Color") {
                Text(item.loaded.hasAlpha ? "\(item.colorSpaceLabel) · Alpha" : item.colorSpaceLabel)
                    .foregroundStyle(.secondary)
            }

            if state.config.preset == .auto && state.explicitModelID == nil {
                LabeledContent("Auto Pick") {
                    Text(item.classification.recommendedPreset.displayName)
                        .fontWeight(.medium)
                }
                Text(item.classification.reason)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if case let .done(elapsed, modelName) = item.status {
                LabeledContent("Result") {
                    Text(String(format: "%.2fs", elapsed))
                        .monospacedDigit()
                        .foregroundStyle(.green)
                }
                Text(modelName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if case let .failed(msg) = item.status {
                Text(msg)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
    }

    private var upscalingSection: some View {
        Section("Model") {
            Picker("Preset", selection: $state.config.preset) {
                ForEach(UpscalePreset.allCases, id: \.self) { preset in
                    Text(preset.displayName).tag(preset)
                }
            }
            .disabled(state.explicitModelID != nil || state.isRunning)
            .onChange(of: state.config.preset) { _, _ in state.persistConfig() }

            Picker("Scale", selection: $state.config.scale) {
                Text("2×").tag(2)
                Text("4×").tag(4)
            }
            .pickerStyle(.segmented)
            .disabled(state.explicitModelID != nil || state.isRunning)
            .onChange(of: state.config.scale) { _, _ in state.persistConfig() }

            Picker("Override", selection: $state.explicitModelID) {
                Text("Automatic").tag(String?.none)
                ForEach(state.availableModels) { model in
                    Text("\(model.displayName) (\(model.scale)×)").tag(Optional(model.id))
                }
            }
            .disabled(state.isRunning)

            Text(state.activeModelLabel(for: state.selectedItem))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var exportSection: some View {
        Section("Export") {
            Picker("Format", selection: $state.config.format) {
                ForEach(OutputFormat.allCases, id: \.self) { fmt in
                    Text(fmt.displayName).tag(fmt)
                }
            }
            .disabled(state.isRunning)
            .onChange(of: state.config.format) { _, _ in state.persistConfig() }

            if state.config.format.supportsLossyQuality {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Quality")
                        Spacer()
                        Text("\(Int((state.config.quality * 100).rounded()))%")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $state.config.quality, in: 0.5...1.0, step: 0.02)
                        .disabled(state.isRunning)
                        .onChange(of: state.config.quality) { _, _ in state.persistConfig() }
                }
            }

            TextField("Filename Suffix", text: $state.config.outputSuffix)
                .disabled(state.isRunning)
                .onChange(of: state.config.outputSuffix) { _, _ in state.persistConfig() }

            Toggle("Preserve EXIF & metadata", isOn: $state.config.preserveMetadata)
                .disabled(state.isRunning)
                .onChange(of: state.config.preserveMetadata) { _, _ in state.persistConfig() }
        }
    }

    private var engineSection: some View {
        Section {
            DisclosureGroup("Engine", isExpanded: $state.showEngineSettings) {
                Picker("Tile Size", selection: $state.config.tileSize) {
                    Text("Auto").tag(Int?.none)
                    Text("256 px").tag(Optional(256))
                    Text("512 px").tag(Optional(512))
                }
                .disabled(state.isRunning)
                .onChange(of: state.config.tileSize) { _, _ in state.persistConfig() }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Seam Overlap")
                        Spacer()
                        Text("\(state.config.tileOverlap) px")
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Slider(
                        value: Binding(
                            get: { Double(state.config.tileOverlap) },
                            set: { state.config.tileOverlap = Int($0.rounded()) }
                        ),
                        in: 8...64,
                        step: 4
                    )
                    .disabled(state.isRunning)
                    .onChange(of: state.config.tileOverlap) { _, _ in state.persistConfig() }
                }

                Picker("Compute", selection: $state.config.compute) {
                    ForEach(ComputePreference.allCases, id: \.self) { pref in
                        Text(pref.displayName).tag(pref)
                    }
                }
                .disabled(state.isRunning)
                .onChange(of: state.config.compute) { _, _ in state.persistConfig() }
            }
        }
    }
}
