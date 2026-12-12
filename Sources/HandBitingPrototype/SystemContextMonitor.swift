import AppKit
import CoreGraphics
import Foundation
import IOKit.ps

enum PowerProfile: String, Sendable, Equatable {
    case acPower = "Plugged In (Continuous)"
    case batteryContinuous = "Battery (Continuous)"
    case batteryBalanced = "Battery (2m ON / 8m OFF)"
    case batterySaver = "Battery Saver (1m ON / 9m OFF)"
    case batteryPaused = "Power Paused"
}

struct SystemContextSnapshot: Sendable, Equatable {
    var isOnACPower: Bool
    var batteryLevel: Int?
    var isLowPowerMode: Bool
    var continuousOnBattery: Bool
    var thermalState: ProcessInfo.ThermalState
    var isScreenLocked: Bool
    var isDisplayAsleep: Bool
    var isSystemAsleep: Bool
    var isSessionActive: Bool
    var isCameraInterrupted: Bool

    var powerProfile: PowerProfile {
        if thermalState == .critical {
            return .batteryPaused
        }
        if isOnACPower {
            return .acPower
        }
        if let batteryLevel, batteryLevel < 20 {
            return .batteryPaused
        }
        if isLowPowerMode || (batteryLevel ?? 100) < 30 {
            return .batterySaver
        }
        if continuousOnBattery {
            return .batteryContinuous
        }
        if (batteryLevel ?? 100) < 40 {
            return .batterySaver
        }
        return .batteryBalanced
    }

    var pauseReason: String? {
        if isSystemAsleep { return "System asleep" }
        if isScreenLocked { return "Screen locked" }
        if isDisplayAsleep { return "Display asleep" }
        if !isSessionActive { return "User session inactive" }
        if isCameraInterrupted { return "Camera in use by another app" }
        if thermalState == .critical { return "Critical thermal state" }
        if !isOnACPower, let batteryLevel, batteryLevel < 20 {
            return "Low battery (\(batteryLevel)%)"
        }
        return nil
    }

    var shouldPauseMonitoring: Bool {
        pauseReason != nil
    }

    static let initial = SystemContextSnapshot(
        isOnACPower: true,
        batteryLevel: nil,
        isLowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
        continuousOnBattery: true,
        thermalState: ProcessInfo.processInfo.thermalState,
        isScreenLocked: false,
        isDisplayAsleep: false,
        isSystemAsleep: false,
        isSessionActive: true,
        isCameraInterrupted: false
    )
}

@MainActor
final class SystemContextMonitor {
    private(set) var snapshot: SystemContextSnapshot = .initial
    var onSnapshotChange: ((SystemContextSnapshot) -> Void)?

    private var workspaceObservers: [NSObjectProtocol] = []
    private var distributedObservers: [NSObjectProtocol] = []
    private var processObservers: [NSObjectProtocol] = []
    private var powerSourceRunLoopSource: CFRunLoopSource?
    private var powerPollTimer: Timer?

    init() {
        refreshPowerState(notify: false)
    }

    func start() {
        stop()
        refreshPowerState(notify: true)
        registerNotifications()
        registerPowerSourceCallback()

        powerPollTimer = Timer.scheduledTimer(withTimeInterval: 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshPowerState(notify: true)
            }
        }
    }

    func stop() {
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers {
            workspaceCenter.removeObserver(observer)
        }
        workspaceObservers.removeAll()

        let distributedCenter = DistributedNotificationCenter.default()
        for observer in distributedObservers {
            distributedCenter.removeObserver(observer)
        }
        distributedObservers.removeAll()

        let defaultCenter = NotificationCenter.default
        for observer in processObservers {
            defaultCenter.removeObserver(observer)
        }
        processObservers.removeAll()

        if let source = powerSourceRunLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode)
            powerSourceRunLoopSource = nil
        }

        powerPollTimer?.invalidate()
        powerPollTimer = nil
    }

    func setCameraInterrupted(_ interrupted: Bool) {
        update { $0.isCameraInterrupted = interrupted }
    }

    func setContinuousOnBattery(_ enabled: Bool) {
        update { $0.continuousOnBattery = enabled }
    }

    nonisolated func secondsSinceLastUserInput() -> TimeInterval {
        let eventTypes: [CGEventType] = [
            .mouseMoved,
            .leftMouseDown,
            .rightMouseDown,
            .keyDown,
            .scrollWheel,
            .flagsChanged
        ]
        let times = eventTypes.map {
            CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0)
        }
        return times.min() ?? .greatestFiniteMagnitude
    }

    private func registerNotifications() {
        let workspaceCenter = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(
            workspaceCenter.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.update { $0.isDisplayAsleep = true } }
            }
        )
        workspaceObservers.append(
            workspaceCenter.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.update { $0.isDisplayAsleep = false } }
            }
        )
        workspaceObservers.append(
            workspaceCenter.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.update { $0.isSystemAsleep = true } }
            }
        )
        workspaceObservers.append(
            workspaceCenter.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.update {
                        $0.isSystemAsleep = false
                        $0.isDisplayAsleep = false
                    }
                    self?.refreshPowerState(notify: true)
                }
            }
        )
        workspaceObservers.append(
            workspaceCenter.addObserver(forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.update { $0.isSessionActive = false } }
            }
        )
        workspaceObservers.append(
            workspaceCenter.addObserver(forName: NSWorkspace.sessionDidBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.update { $0.isSessionActive = true } }
            }
        )

        let distributedCenter = DistributedNotificationCenter.default()
        distributedObservers.append(
            distributedCenter.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.update { $0.isScreenLocked = true } }
            }
        )
        distributedObservers.append(
            distributedCenter.addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.update { $0.isScreenLocked = false } }
            }
        )

        let defaultCenter = NotificationCenter.default
        processObservers.append(
            defaultCenter.addObserver(forName: Notification.Name.NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refreshPowerState(notify: true) }
            }
        )
        processObservers.append(
            defaultCenter.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.refreshPowerState(notify: true) }
            }
        )
    }

    private func registerPowerSourceCallback() {
        let context = Unmanaged.passUnretained(self).toOpaque()
        let callback: IOPowerSourceCallbackType = { context in
            guard let context else { return }
            let monitor = Unmanaged<SystemContextMonitor>.fromOpaque(context).takeUnretainedValue()
            Task { @MainActor in
                monitor.refreshPowerState(notify: true)
            }
        }

        if let source = IOPSNotificationCreateRunLoopSource(callback, context)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
            powerSourceRunLoopSource = source
        }
    }

    private func refreshPowerState(notify: Bool) {
        let (isAC, batteryPct) = Self.readPowerSource()
        let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        let thermal = ProcessInfo.processInfo.thermalState

        var next = snapshot
        next.isOnACPower = isAC
        next.batteryLevel = batteryPct
        next.isLowPowerMode = lowPower
        next.thermalState = thermal

        if next != snapshot {
            snapshot = next
            if notify {
                onSnapshotChange?(snapshot)
            }
        }
    }

    private func update(_ mutate: (inout SystemContextSnapshot) -> Void) {
        var next = snapshot
        mutate(&next)
        if next != snapshot {
            snapshot = next
            onSnapshotChange?(snapshot)
        }
    }

    private static func readPowerSource() -> (isOnACPower: Bool, batteryLevel: Int?) {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef],
              !sources.isEmpty else {
            return (true, nil)
        }

        var isOnAC = true
        var batteryLevel: Int?

        for source in sources {
            guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any] else {
                continue
            }

            if let powerState = description[kIOPSPowerSourceStateKey as String] as? String {
                isOnAC = (powerState == kIOPSACPowerValue as String)
            }

            if let current = description[kIOPSCurrentCapacityKey as String] as? Int,
               let maxCap = description[kIOPSMaxCapacityKey as String] as? Int,
               maxCap > 0 {
                batteryLevel = Int((Double(current) / Double(maxCap) * 100.0).rounded())
            }
        }

        return (isOnAC, batteryLevel)
    }
}
