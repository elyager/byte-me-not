import AppKit
import ByteMeNotCore
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let biteLogStore = BiteLogStore()
    lazy var cameraService = CameraService(biteLogStore: biteLogStore)
    let updaterController = UpdaterController()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        cameraService.start()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        false
    }

    func applicationWillTerminate(_ notification: Notification) {
        cameraService.stopSynchronously()
    }
}

@main
struct HandBitingPrototypeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuBarMenuView(
                cameraService: appDelegate.cameraService,
                biteLogStore: appDelegate.biteLogStore,
                updaterController: appDelegate.updaterController
            )
        } label: {
            MenuBarLabelView(cameraService: appDelegate.cameraService)
        }

        Window("Byte Me Not", id: "main") {
            ContentView(
                cameraService: appDelegate.cameraService,
                biteLogStore: appDelegate.biteLogStore,
                updaterController: appDelegate.updaterController
            )
        }
        .windowResizability(.contentMinSize)
        .defaultSize(width: 1160, height: 740)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") {
                    appDelegate.updaterController.checkForUpdates()
                }
                .disabled(!appDelegate.updaterController.canCheckForUpdates)
            }
        }

        Window("Activity History", id: "history") {
            BiteHistoryView(store: appDelegate.biteLogStore)
        }
        .defaultSize(width: 620, height: 600)
    }
}

private struct MenuBarLabelView: View {
    @ObservedObject var cameraService: CameraService

    var body: some View {
        Image(systemName: iconName)
            .accessibilityLabel("Byte Me Not")
    }

    private var iconName: String {
        if cameraService.isAlerting {
            return "exclamationmark.triangle.fill"
        }
        if cameraService.monitoringSnapshot.phase == .suspended {
            return "hand.raised.slash"
        }
        return "hand.raised.fill"
    }
}

private struct MenuBarMenuView: View {
    @ObservedObject var cameraService: CameraService
    let biteLogStore: BiteLogStore
    @ObservedObject var updaterController: UpdaterController
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text("Status: \(cameraService.statusText)")
        Text("Today (7 AM–7 AM): \(biteLogStore.todayBiteCount) \(biteLogStore.todayBiteCount == 1 ? "bite" : "bites"), \(biteLogStore.todayTooCloseCount) too close")

        Divider()

        Button("Open Byte Me Not") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }

        Button("Activity History…") {
            biteLogStore.refreshDateBuckets()
            openWindow(id: "history")
            NSApp.activate(ignoringOtherApps: true)
        }

        if cameraService.monitoringSnapshot.phase == .suspended {
            Button("Start Monitoring") {
                cameraService.start()
            }
        } else {
            Button("Stop Monitoring") {
                cameraService.stop()
            }
        }

        Toggle("Sound Alerts", isOn: $cameraService.isSoundEnabled)
        Toggle("Continuous on Battery", isOn: $cameraService.isContinuousOnBattery)

        Divider()

        Button("Check for Updates…") {
            updaterController.checkForUpdates()
        }
        .disabled(!updaterController.canCheckForUpdates)

        Divider()

        Button("Quit Byte Me Not") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q")
    }
}
