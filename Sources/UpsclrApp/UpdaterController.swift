import Combine
import Foundation
import Observation
import Sparkle

/// Wraps Sparkle 2 (`SPUStandardUpdaterController`) cleanly for SwiftUI menu items and Settings.
/// Automatically stays dormant when launched outside a signed `.app` bundle (e.g. `swift run`).
@MainActor
@Observable
final class UpdaterController {
    static let shared = UpdaterController()

    private let controller: SPUStandardUpdaterController?
    private var cancellable: AnyCancellable?

    var canCheckForUpdates: Bool = false
    var automaticallyChecksForUpdates: Bool = true {
        didSet {
            guard let updater = controller?.updater else { return }
            if updater.automaticallyChecksForUpdates != automaticallyChecksForUpdates {
                updater.automaticallyChecksForUpdates = automaticallyChecksForUpdates
            }
        }
    }

    var isAvailable: Bool {
        controller != nil
    }

    private init() {
        guard Bundle.main.bundlePath.hasSuffix(".app") else {
            self.controller = nil
            return
        }
        let standard = SPUStandardUpdaterController(
            startingUpdater: true,
            updaterDelegate: nil,
            userDriverDelegate: nil
        )
        self.controller = standard
        self.automaticallyChecksForUpdates = standard.updater.automaticallyChecksForUpdates
        self.canCheckForUpdates = standard.updater.canCheckForUpdates
        self.cancellable = standard.updater.publisher(for: \.canCheckForUpdates)
            .receive(on: RunLoop.main)
            .sink { [weak self] value in
                self?.canCheckForUpdates = value
            }
    }

    func checkForUpdates() {
        controller?.checkForUpdates(nil)
    }
}
