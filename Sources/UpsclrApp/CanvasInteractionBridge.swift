import AppKit
import SwiftUI

/// Bridges native AppKit events for macOS trackpad scroll-pan, pinch-zoom, double-click Fit/100%,
/// Spacebar hold-to-peek original, and native macOS window tabbing + focus tracking.
struct CanvasInteractionBridge: NSViewRepresentable {
    let state: DocumentState

    func makeNSView(context: Context) -> InteractionMonitorView {
        let view = InteractionMonitorView()
        view.state = state
        return view
    }

    func updateNSView(_ nsView: InteractionMonitorView, context: Context) {
        nsView.state = state
    }
}

final class InteractionMonitorView: NSView {
    weak var state: DocumentState?
    private var localKeyMonitor: Any?
    private var localScrollMonitor: Any?
    private var localMagnifyMonitor: Any?
    private var windowKeyObserver: NSObjectProtocol?

    override var acceptsFirstResponder: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // Transparent to SwiftUI clicks and drag gestures; events are monitored cleanly at window scope
        nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        tearDownMonitors()
        guard let window else { return }

        window.tabbingMode = .preferred

        if let state {
            if window.isKeyWindow {
                WindowCoordinator.shared.activeWindowID = state.windowID
            }
            windowKeyObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didBecomeKeyNotification,
                object: window,
                queue: .main
            ) { [weak state] _ in
                Task { @MainActor in
                    if let id = state?.windowID {
                        WindowCoordinator.shared.activeWindowID = id
                    }
                }
            }
        }

        // Spacebar: toggle Play/Pause for video, or hold-to-peek original for upscaled images
        localKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            guard let self, let window = self.window, window.isKeyWindow, let state = self.state else {
                return event
            }
            guard event.keyCode == 49 else { return event } // Spacebar
            if window.firstResponder is NSTextView {
                return event
            }
            if state.selectedItem?.isVideo == true {
                if event.type == .keyDown && !event.isARepeat {
                    Task { @MainActor in
                        state.toggleVideoPlayPause()
                    }
                }
                return nil
            }
            guard state.selectedItem?.upscaledNSImage != nil else {
                return event
            }
            if event.type == .keyDown {
                if !event.isARepeat {
                    Task { @MainActor in
                        state.isPeekingOriginal = true
                    }
                }
                return nil
            } else if event.type == .keyUp {
                Task { @MainActor in
                    state.isPeekingOriginal = false
                }
                return nil
            }
            return event
        }

        // Two-finger trackpad scroll-pan (or Option+scroll zoom) when cursor is over this canvas view
        localScrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self, let window = self.window, event.window === window, let state = self.state else {
                return event
            }
            let localPt = self.convert(event.locationInWindow, from: nil)
            guard self.bounds.contains(localPt), state.selectedItem != nil else {
                return event
            }
            if event.modifierFlags.contains(.option) {
                let factor = event.scrollingDeltaY > 0 ? 1.06 : 0.94
                Task { @MainActor in
                    state.stepZoom(by: factor)
                }
                return nil
            }
            if !state.isFitMode {
                let dx = event.scrollingDeltaX * (event.hasPreciseScrollingDeltas ? 1.0 : 8.0)
                let dy = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1.0 : 8.0)
                Task { @MainActor in
                    state.applyScrollPan(deltaX: dx, deltaY: dy)
                }
                return nil
            }
            return event
        }

        // Native AppKit trackpad pinch-to-zoom
        localMagnifyMonitor = NSEvent.addLocalMonitorForEvents(matching: .magnify) { [weak self] event in
            guard let self, let window = self.window, event.window === window, let state = self.state else {
                return event
            }
            let localPt = self.convert(event.locationInWindow, from: nil)
            guard self.bounds.contains(localPt), state.selectedItem != nil else {
                return event
            }
            let mag = event.magnification
            Task { @MainActor in
                state.applyPinchMagnification(mag)
            }
            return nil
        }
    }

    private func tearDownMonitors() {
        if let m = localKeyMonitor { NSEvent.removeMonitor(m); localKeyMonitor = nil }
        if let m = localScrollMonitor { NSEvent.removeMonitor(m); localScrollMonitor = nil }
        if let m = localMagnifyMonitor { NSEvent.removeMonitor(m); localMagnifyMonitor = nil }
        if let obs = windowKeyObserver { NotificationCenter.default.removeObserver(obs); windowKeyObserver = nil }
    }

    deinit {
        // Deinit runs on main thread for NSView teardown
        MainActor.assumeIsolated {
            tearDownMonitors()
        }
    }
}
