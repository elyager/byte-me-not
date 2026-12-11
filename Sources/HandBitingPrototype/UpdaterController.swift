import AppKit
import Combine
import Foundation
import Sparkle

@MainActor
final class UpdaterController: ObservableObject {
    @Published private(set) var canCheckForUpdates = false

    private let updaterController: SPUStandardUpdaterController?
    private var cancellable: AnyCancellable?

    init() {
        // Sparkle requires running from a signed .app bundle with SUFeedURL in Info.plist.
        let hasAppBundle = Bundle.main.bundlePath.hasSuffix(".app")
            && Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil

        if hasAppBundle {
            let controller = SPUStandardUpdaterController(
                startingUpdater: true,
                updaterDelegate: nil,
                userDriverDelegate: nil
            )
            self.updaterController = controller
            self.cancellable = controller.updater.publisher(for: \.canCheckForUpdates)
                .receive(on: RunLoop.main)
                .sink { [weak self] canCheck in
                    self?.canCheckForUpdates = canCheck
                }
        } else {
            self.updaterController = nil
            self.canCheckForUpdates = false
        }
    }

    func checkForUpdates() {
        NSApp.activate(ignoringOtherApps: true)
        updaterController?.checkForUpdates(nil)
    }
}
