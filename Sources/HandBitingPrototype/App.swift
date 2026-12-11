import SwiftUI

@main
struct HandBitingPrototypeApp: App {
    @StateObject private var cameraService = CameraService()
    @StateObject private var updaterController = UpdaterController()

    var body: some Scene {
        WindowGroup {
            ContentView(
                cameraService: cameraService,
                updaterController: updaterController
            )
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
