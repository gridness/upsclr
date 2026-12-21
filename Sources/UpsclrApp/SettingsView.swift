import AppKit
import SwiftUI
import UpsclrCore

struct SettingsView: View {
    @Bindable var coordinator: WindowCoordinator
    @Bindable var updater: UpdaterController = .shared

    var body: some View {
        TabView {
            generalTab
                .tabItem { Label("General", systemImage: "slider.horizontal.3") }

            modelsTab
                .tabItem { Label("Models", systemImage: "cpu") }

            integrationsTab
                .tabItem { Label("Integrations", systemImage: "puzzlepiece.extension") }
        }
        .frame(width: 560, height: 500)
        .safeAreaInset(edge: .bottom) {
            if let message = coordinator.settingsMessage {
                HStack(spacing: 8) {
                    Image(systemName: coordinator.settingsMessageIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(coordinator.settingsMessageIsError ? .orange : .green)
                        .font(.caption)
                    Text(message)
                        .font(.caption)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    Button {
                        coordinator.settingsMessage = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2)
                    }
                    .buttonStyle(.borderless)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color(nsColor: .controlBackgroundColor))
                .overlay(alignment: .top) { Divider() }
            }
        }
        .onAppear {
            coordinator.reloadEnvironment()
        }
    }

    private var generalTab: some View {
        Form {
            Section("Shared Defaults (~/.config/upsclr/config.json)") {
                Picker("Default Preset", selection: $coordinator.sharedConfig.preset) {
                    ForEach(UpscalePreset.allCases, id: \.self) { p in
                        Text(p.displayName).tag(p)
                    }
                }
                .onChange(of: coordinator.sharedConfig.preset) { _, _ in
                    coordinator.saveSharedConfig(coordinator.sharedConfig)
                }

                Picker("Default Scale", selection: $coordinator.sharedConfig.scale) {
                    Text("2×").tag(2)
                    Text("4×").tag(4)
                }
                .onChange(of: coordinator.sharedConfig.scale) { _, _ in
                    coordinator.saveSharedConfig(coordinator.sharedConfig)
                }

                Picker("Default Format", selection: $coordinator.sharedConfig.format) {
                    ForEach(OutputFormat.allCases, id: \.self) { f in
                        Text(f.displayName).tag(f)
                    }
                }
                .onChange(of: coordinator.sharedConfig.format) { _, _ in
                    coordinator.saveSharedConfig(coordinator.sharedConfig)
                }

                TextField("Output Filename Suffix", text: $coordinator.sharedConfig.outputSuffix)
                    .onChange(of: coordinator.sharedConfig.outputSuffix) { _, _ in
                        coordinator.saveSharedConfig(coordinator.sharedConfig)
                    }

                Toggle("Preserve EXIF, IPTC, and GPS metadata", isOn: $coordinator.sharedConfig.preserveMetadata)
                    .onChange(of: coordinator.sharedConfig.preserveMetadata) { _, _ in
                        coordinator.saveSharedConfig(coordinator.sharedConfig)
                    }
            }

            Section("Video Defaults") {
                Picker("Video Engine", selection: $coordinator.sharedConfig.videoEngine) {
                    ForEach(VideoEnginePreference.allCases, id: \.self) { e in
                        Text(e.displayName).tag(e)
                    }
                }
                .onChange(of: coordinator.sharedConfig.videoEngine) { _, _ in
                    coordinator.saveSharedConfig(coordinator.sharedConfig)
                }

                Picker("Frame Generation", selection: $coordinator.sharedConfig.videoFPS) {
                    ForEach(FrameRateTarget.presets, id: \.self) { f in
                        Text(f.displayName).tag(f)
                    }
                }
                .onChange(of: coordinator.sharedConfig.videoFPS) { _, _ in
                    coordinator.saveSharedConfig(coordinator.sharedConfig)
                }

                Picker("Video Codec", selection: $coordinator.sharedConfig.videoCodec) {
                    ForEach(VideoCodec.allCases, id: \.self) { c in
                        Text(c.displayName).tag(c)
                    }
                }
                .onChange(of: coordinator.sharedConfig.videoCodec) { _, _ in
                    coordinator.saveSharedConfig(coordinator.sharedConfig)
                }
            }

            Section("Finder Quick Actions") {
                Picker("When Clicked in Finder", selection: $coordinator.sharedConfig.quickActionBehavior) {
                    ForEach(QuickActionBehavior.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .onChange(of: coordinator.sharedConfig.quickActionBehavior) { _, _ in
                    coordinator.saveSharedConfig(coordinator.sharedConfig)
                }
            }

            Section("Updates") {
                Toggle("Automatically check for updates", isOn: $updater.automaticallyChecksForUpdates)
                    .disabled(!updater.isAvailable)

                HStack {
                    Text("Upsclr v\(UpsclrInfo.version)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("Check for Updates…") {
                        updater.checkForUpdates()
                    }
                    .disabled(!updater.canCheckForUpdates)
                }
            }

            Section {
                HStack {
                    Button("Reveal Config File") {
                        let url = coordinator.configStore.fileURL
                        if !FileManager.default.fileExists(atPath: url.path) {
                            coordinator.saveSharedConfig(coordinator.sharedConfig)
                        }
                        NSWorkspace.shared.activateFileViewerSelecting([url])
                    }
                    Spacer()
                    Button("Reset Defaults") {
                        coordinator.resetSharedConfig()
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var modelsTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Installed Core ML Models (\(coordinator.availableModels.count))")
                    .font(.headline)
                Spacer()
                Button("Open Custom Folder") {
                    coordinator.openCustomModelsFolder()
                }
                Button("Reload") {
                    coordinator.reloadEnvironment()
                }
            }

            List(coordinator.availableModels) { model in
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(model.displayName)
                            .font(.subheadline.weight(.semibold))
                        Spacer()
                        Text("\(model.scale)× · \(model.architecture)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        Text(String(format: "%.1f MB", Double(model.sizeBytes) / 1_048_576.0))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Text(model.description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Text("ID: \(model.id) · License: \(model.license) · \(model.author)")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                .padding(.vertical, 3)
            }
            .listStyle(.inset)

            GroupBox("Apple VideoToolbox Video Engines") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Apple Temporal Super-Resolution (≤1080p)")
                                .font(.subheadline.weight(.medium))
                            Text(coordinator.videoCapabilities.appleSuperResolutionModelState.displayName)
                                .font(.caption)
                                .foregroundStyle(coordinator.videoCapabilities.appleSuperResolutionModelState == .ready ? .green : .secondary)
                        }
                        Spacer()
                        if coordinator.isDownloadingAppleSR {
                            ProgressView(value: coordinator.appleSRDownloadProgress)
                                .frame(width: 80)
                        } else if coordinator.videoCapabilities.appleSuperResolutionSupported
                            && coordinator.videoCapabilities.appleSuperResolutionModelState == .downloadRequired
                        {
                            Button("Download") {
                                coordinator.downloadAppleSRModel()
                            }
                            .controlSize(.small)
                        }
                    }

                    Divider()

                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("VideoToolbox Frame Rate Conversion (≤8K)")
                                .font(.subheadline.weight(.medium))
                            Text(coordinator.videoCapabilities.frameRateConversionSupported ? "Ready (built into macOS)" : "Requires macOS 15.4+ on Apple Silicon")
                                .font(.caption)
                                .foregroundStyle(coordinator.videoCapabilities.frameRateConversionSupported ? .green : .secondary)
                        }
                        Spacer()
                    }
                }
                .padding(.vertical, 2)
            }
        }
        .padding(16)
    }

    private var integrationsTab: some View {
        let allQAInstalled = !coordinator.quickActionStatuses.isEmpty && coordinator.quickActionStatuses.allSatisfy(\.installed)
        let anyQAInstalled = coordinator.quickActionStatuses.contains(where: \.installed)
        let allQAUpToDate = allQAInstalled && coordinator.quickActionStatuses.allSatisfy(\.upToDate)

        return Form {
            Section("Finder Quick Actions (~/Library/Services)") {
                ForEach(QuickActionKind.allCases, id: \.self) { kind in
                    let status = coordinator.quickActionStatuses.first { $0.action == kind.rawValue }
                    HStack(spacing: 10) {
                        Image(systemName: kind.symbolName)
                            .foregroundStyle(.secondary)
                            .frame(width: 18)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(kind.displayName)
                                .font(.subheadline.weight(.medium))
                            Text(kind.subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(
                            status?.installed == true
                                ? (status?.upToDate == true ? "Installed" : "Update available")
                                : "Not installed"
                        )
                        .font(.caption)
                        .foregroundStyle(status?.installed == true ? .green : .secondary)
                    }
                }

                HStack {
                    Button("Extensions Settings…") {
                        coordinator.openFinderExtensionsSettings()
                    }
                    Spacer()
                    if anyQAInstalled {
                        Button("Remove") {
                            coordinator.uninstallQuickActions()
                        }
                    }
                    Button(allQAInstalled ? (allQAUpToDate ? "Reinstall" : "Update") : "Install Quick Actions") {
                        coordinator.installQuickActions()
                    }
                    .buttonStyle(.borderedProminent)
                }
            }

            Section("Built-in CLI (v\(UpsclrInfo.version))") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Command-Line Tool")
                            .font(.subheadline.weight(.medium))
                        Text(coordinator.cliStatus.installed ? coordinator.cliStatus.linkPath : "Not linked into ~/.local/bin/upsclr")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(coordinator.cliStatus.pointsToEmbedded ? "Re-link CLI" : "Install CLI") {
                        coordinator.installCLILink()
                    }
                }
            }

            Section("Shell Autocompletions") {
                ForEach(ShellKind.allCases, id: \.self) { shell in
                    let status = coordinator.completionStatuses.first { $0.shell == shell.rawValue }
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(shell.rawValue)
                                .font(.subheadline.weight(.medium))
                            Text(status?.path ?? shell.defaultCompletionFileURL().path)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        Spacer()
                        Button(status?.installed == true ? "Update" : "Install") {
                            coordinator.installShellCompletions(shell: shell)
                        }
                    }
                }
            }

            Section("Agent Skill (SKILL.md)") {
                ForEach(SkillTarget.allCases, id: \.self) { target in
                    let status = coordinator.skillStatuses.first { $0.target == target.rawValue }
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(target.displayName)
                                .font(.subheadline.weight(.medium))
                            Text(
                                status?.installed == true
                                    ? (status?.upToDate == true ? "Installed (v\(UpsclrInfo.version))" : "Installed (update available)")
                                    : "Not installed"
                            )
                            .font(.caption)
                            .foregroundStyle(status?.installed == true ? .green : .secondary)
                        }
                        Spacer()
                        Button(status?.installed == true ? "Update" : "Install") {
                            coordinator.installSkill(target: target)
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}
