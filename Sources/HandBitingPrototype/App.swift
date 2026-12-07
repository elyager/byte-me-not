import SwiftUI

@main
struct HandBitingPrototypeApp: App {
    @StateObject private var cameraService = CameraService()

    var body: some Scene {
        WindowGroup {
            ContentView(cameraService: cameraService)
        }
        .windowResizability(.contentSize)
        .defaultSize(width: 1000, height: 760)
    }
}
