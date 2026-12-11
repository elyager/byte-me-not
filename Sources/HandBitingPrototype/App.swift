import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    var onWillTerminate: (@MainActor () -> Void)?

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            onWillTerminate?()
        }
    }
}

@main
struct HandBitingPrototypeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var cameraService = CameraService()
    @StateObject private var updaterController = UpdaterController()

    var body: some Scene {
        WindowGroup {
            ContentView(
                cameraService: cameraService,
                updaterController: updaterController
            )
            .onAppear {
                let service = cameraService
                appDelegate.onWillTerminate = { [weak service] in
                    service?.stopSynchronously()
                }
            }
        }
        .windowResizability(.contentSize)
        .defaultSize(width: 1000, height: 760)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") {
                    updaterController.checkForUpdates()
                }
                .disabled(!updaterController.canCheckForUpdates)
            }
        }
    }
}
