import AppKit
import SwiftUI
import UpsclrCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationWillFinishLaunching(_ notification: Notification) {
        NSWindow.allowsAutomaticWindowTabbing = true
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        QuickActionNotifier.shared.configure()
        NSApp.activate(ignoringOtherApps: true)

        // Pick up any image/video file paths passed on command line (e.g. `upsclr gui photo.jpg`)
        let cliPaths = CommandLine.arguments.dropFirst().filter { !$0.hasPrefix("-") }
        if !cliPaths.isEmpty {
            let urls = cliPaths.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) }
            WindowCoordinator.shared.handleIncomingFiles(urls)
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        WindowCoordinator.shared.handleIncomingURLs(urls)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            WindowCoordinator.shared.suppressInitialEmptyWorkspaceWindow = false
        }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }
}

private struct WorkspaceWindowAccessor: NSViewRepresentable {
    let windowID: UUID

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            if let window = view.window {
                WindowCoordinator.shared.registerWorkspaceWindow(window, for: windowID)
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if let window = nsView.window {
            WindowCoordinator.shared.registerWorkspaceWindow(window, for: windowID)
        }
    }
}

private struct WindowRootView: View {
    let windowID: UUID
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let state = WindowCoordinator.shared.session(for: windowID)
        MainWorkspaceView(state: state)
            .background(WorkspaceWindowAccessor(windowID: windowID))
            .onAppear {
                WindowCoordinator.shared.openNewWindowAction = {
                    openWindow(id: "workspace", value: UUID())
                }
                WindowCoordinator.shared.activeWindowID = windowID
            }
            .onDisappear {
                WindowCoordinator.shared.removeSession(for: windowID)
            }
    }
}

@main
struct UpsclrApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    private let coordinator = WindowCoordinator.shared
    private let updater = UpdaterController.shared

    var body: some Scene {
        WindowGroup(id: "workspace", for: UUID.self) { $windowID in
            WindowRootView(windowID: windowID)
                .frame(minWidth: 780, minHeight: 540)
        } defaultValue: {
            UUID()
        }
        .windowToolbarStyle(.unified(showsTitle: true))
        .defaultSize(width: 1120, height: 720)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") {
                    updater.checkForUpdates()
                }
                .disabled(!updater.canCheckForUpdates)
            }

            CommandGroup(after: .newItem) {
                Button("Open Images or Videos…") {
                    coordinator.activeSession?.presentOpenPanel()
                }
                .keyboardShortcut("o", modifiers: .command)

                Button("Paste Image or File") {
                    coordinator.activeSession?.pasteFromClipboard()
                }
                .keyboardShortcut("v", modifiers: .command)

                Divider()

                Button("Save Output…") {
                    coordinator.activeSession?.saveSelected()
                }
                .keyboardShortcut("s", modifiers: .command)
                .disabled(coordinator.activeSession?.selectedItem?.isCompleted != true)

                Button("Export All…") {
                    coordinator.activeSession?.exportAll()
                }
                .keyboardShortcut("s", modifiers: [.command, .shift])
                .disabled((coordinator.activeSession?.completedCount ?? 0) == 0)
            }

            CommandMenu("Upscale") {
                Button("Upscale Current") {
                    coordinator.activeSession?.upscaleSelected()
                }
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(coordinator.activeSession?.selectedItem == nil || coordinator.activeSession?.isRunning == true)

                Button("Upscale All") {
                    coordinator.activeSession?.upscaleAll()
                }
                .keyboardShortcut(.return, modifiers: [.command, .shift])
                .disabled((coordinator.activeSession?.items.isEmpty ?? true) || coordinator.activeSession?.isRunning == true)

                Button("Cancel") {
                    coordinator.activeSession?.cancelActiveTask()
                }
                .keyboardShortcut(".", modifiers: .command)
                .disabled(coordinator.activeSession?.isRunning != true)

                Divider()

                Button("Copy Upscaled Image") {
                    coordinator.activeSession?.copySelectedToClipboard()
                }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(coordinator.activeSession?.selectedItem?.upscaledResult == nil)

                Divider()

                Menu("Preset") {
                    ForEach(UpscalePreset.allCases, id: \.self) { preset in
                        Button(preset.displayName) {
                            if let s = coordinator.activeSession {
                                s.explicitModelID = nil
                                s.config.preset = preset
                                s.persistConfig()
                            }
                        }
                    }
                }

                Menu("Scale") {
                    Button("2×") {
                        if let s = coordinator.activeSession {
                            s.explicitModelID = nil
                            s.config.scale = 2
                            s.persistConfig()
                        }
                    }
                    Button("4×") {
                        if let s = coordinator.activeSession {
                            s.explicitModelID = nil
                            s.config.scale = 4
                            s.persistConfig()
                        }
                    }
                }
            }

            CommandMenu("View") {
                Button("Toggle Inspector") {
                    coordinator.activeSession?.toggleInspector()
                }
                .keyboardShortcut("i", modifiers: .command)

                Divider()

                Button("Split Compare") { coordinator.activeSession?.compareMode = .split }
                    .keyboardShortcut("1", modifiers: [.command, .option])
                Button("After Only") { coordinator.activeSession?.compareMode = .after }
                    .keyboardShortcut("2", modifiers: [.command, .option])
                Button("Before Only") { coordinator.activeSession?.compareMode = .before }
                    .keyboardShortcut("3", modifiers: [.command, .option])

                Divider()

                Button("Zoom to Fit") { coordinator.activeSession?.resetZoomToFit() }
                    .keyboardShortcut("0", modifiers: .command)
                Button("Actual Size (100%)") { coordinator.activeSession?.setZoom(1.0) }
                    .keyboardShortcut("1", modifiers: .command)
                Button("Zoom 200%") { coordinator.activeSession?.setZoom(2.0) }
                    .keyboardShortcut("2", modifiers: .command)
                Button("Zoom In") { coordinator.activeSession?.stepZoom(by: 1.25) }
                    .keyboardShortcut("+", modifiers: .command)
                Button("Zoom Out") { coordinator.activeSession?.stepZoom(by: 0.8) }
                    .keyboardShortcut("-", modifiers: .command)
            }
        }

        Settings {
            SettingsView(coordinator: coordinator)
        }
    }
}
