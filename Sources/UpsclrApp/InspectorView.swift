import SwiftUI
import UpsclrCore

struct InspectorView: View {
    @Bindable var state: DocumentState

    var body: some View {
        Form {
            if let item = state.selectedItem {
                if let meta = item.videoMetadata {
                    videoInfoSection(for: item, metadata: meta)
                    videoUpscalingSection(for: item, metadata: meta)
                    frameGenSection(metadata: meta)
                    videoExportSection
                    engineSection
                } else {
                    imageSection(for: item)
                    upscalingSection
                    exportSection
                    engineSection
                }
            } else {
                upscalingSection
                exportSection
                engineSection
            }
        }
        .formStyle(.grouped)
        .controlSize(.small)
    }

    // MARK: - Image Sections

    private func imageSection(for item: UpscaleItem) -> some View {
        let target = state.predictedOutputSize(for: item)
        return Section("Image") {
            LabeledContent("Original") {
                Text("\(String(item.width)) × \(String(item.height))")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            LabeledContent("Target") {
                Text("\(String(target.width)) × \(String(target.height))")
                    .monospacedDigit()
                    .fontWeight(.medium)
            }

            LabeledContent("Color") {
                Text(item.hasAlpha ? "\(item.colorSpaceLabel) · Alpha" : item.colorSpaceLabel)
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

    // MARK: - Video Sections

    private func videoInfoSection(for item: UpscaleItem, metadata: VideoMetadata) -> some View {
        let target = state.predictedOutputSize(for: item)
        let targetFPS = state.config.videoFPS.resolvedTargetFPS(sourceFPS: metadata.nominalFPS)
        return Section("Video") {
            LabeledContent("Original") {
                Text("\(String(metadata.width)) × \(String(metadata.height)) · \(formatFPS(metadata.nominalFPS))")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            LabeledContent("Target") {
                Text("\(String(target.width)) × \(String(target.height)) · \(formatFPS(targetFPS))")
                    .monospacedDigit()
                    .fontWeight(.medium)
            }

            LabeledContent("Length") {
                Text("\(formatDuration(metadata.durationSeconds)) · \(metadata.hasAudio ? "Audio" : "No Audio")")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }

            LabeledContent("Color") {
                Text("\(metadata.codecName) · \(metadata.colorSpaceLabel)")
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

    private func videoUpscalingSection(for item: UpscaleItem, metadata: VideoMetadata) -> some View {
        Section("Upscaling") {
            Picker("Engine", selection: $state.config.videoEngine) {
                ForEach(VideoEnginePreference.allCases, id: \.self) { engine in
                    Text(engine.displayName).tag(engine)
                }
            }
            .disabled(state.isRunning || state.videoScale == 1)
            .onChange(of: state.config.videoEngine) { _, _ in state.persistConfig() }

            Picker("Scale", selection: $state.videoScale) {
                Text("1×").tag(1)
                Text("2×").tag(2)
                Text("4×").tag(4)
            }
            .pickerStyle(.segmented)
            .disabled(state.explicitModelID != nil || state.isRunning)
            .onChange(of: state.videoScale) { _, newScale in
                if newScale == 2 || newScale == 4 {
                    state.config.scale = newScale
                    state.persistConfig()
                }
            }

            Picker("Preset", selection: $state.config.preset) {
                ForEach(UpscalePreset.allCases, id: \.self) { preset in
                    Text(preset.displayName).tag(preset)
                }
            }
            .disabled(state.explicitModelID != nil || state.isRunning || state.videoScale == 1)
            .onChange(of: state.config.preset) { _, _ in state.persistConfig() }

            if state.config.videoEngine != .apple && state.videoScale > 1 {
                Picker("Core ML Model", selection: $state.explicitModelID) {
                    Text("Automatic").tag(String?.none)
                    ForEach(state.availableModels) { model in
                        Text("\(model.displayName) (\(model.scale)×)").tag(Optional(model.id))
                    }
                }
                .disabled(state.isRunning)
            }

            Text(state.resolvedVideoEngineLabel(for: item))
                .font(.caption)
                .foregroundStyle(.secondary)

            if state.videoCapabilities.appleSuperResolutionSupported
                && state.videoCapabilities.appleSuperResolutionModelState == .downloadRequired
                && state.config.videoEngine != .coreml
                && metadata.width <= 1920 && metadata.height <= 1080
            {
                HStack {
                    Text("Apple SR model needs a one-time download.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    if state.isDownloadingAppleSR {
                        ProgressView(value: state.appleSRDownloadProgress)
                            .frame(width: 60)
                    } else {
                        Button("Download") {
                            state.downloadAppleSRModel()
                        }
                        .controlSize(.mini)
                    }
                }
            }
        }
    }

    private func frameGenSection(metadata: VideoMetadata) -> some View {
        Section("Frame Generation") {
            Picker("Target FPS", selection: $state.config.videoFPS) {
                ForEach(FrameRateTarget.presets, id: \.self) { target in
                    Text(target.displayName).tag(target)
                }
            }
            .disabled(state.isRunning || !state.videoCapabilities.frameRateConversionSupported)
            .onChange(of: state.config.videoFPS) { _, _ in state.persistConfig() }

            if state.videoCapabilities.frameRateConversionSupported {
                if state.config.videoFPS.requiresInterpolation(sourceFPS: metadata.nominalFPS) {
                    let targetFPS = state.config.videoFPS.resolvedTargetFPS(sourceFPS: metadata.nominalFPS)
                    Text("VideoToolbox optical-flow interpolation (\(formatFPS(metadata.nominalFPS)) → \(formatFPS(targetFPS))) with scene-cut protection.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Keeps original \(formatFPS(metadata.nominalFPS)) frame timing.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                Text("Requires macOS 15.4+ on Apple Silicon.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var videoExportSection: some View {
        Section("Export") {
            Picker("Codec", selection: $state.config.videoCodec) {
                ForEach(VideoCodec.allCases, id: \.self) { codec in
                    Text(codec.displayName).tag(codec)
                }
            }
            .disabled(state.isRunning)
            .onChange(of: state.config.videoCodec) { _, _ in state.persistConfig() }

            if state.config.videoCodec.supportsQualitySlider {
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

            Toggle("Keep original audio (passthrough)", isOn: $state.videoPreserveAudio)
                .disabled(state.isRunning)
        }
    }

    // MARK: - Shared Image Sections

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
            .onChange(of: state.config.scale) { _, newScale in
                state.videoScale = newScale
                state.persistConfig()
            }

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
            DisclosureGroup("Core ML Engine", isExpanded: $state.showEngineSettings) {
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

    private func formatFPS(_ fps: Double) -> String {
        if abs(fps.rounded() - fps) < 0.05 {
            return "\(Int(fps.rounded())) fps"
        }
        return String(format: "%.2f fps", fps)
    }

    private func formatDuration(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.rounded()))
        let mins = total / 60
        let secs = total % 60
        return String(format: "%d:%02d", mins, secs)
    }
}
