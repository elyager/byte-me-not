import AppKit
import Foundation

final class SoundAlertManager {
    private var timer: Timer?
    private(set) var isAlerting = false

    func startAlerting() {
        guard !isAlerting else { return }
        isAlerting = true
        playTick()
        timer = Timer.scheduledTimer(withTimeInterval: 0.8, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.playTick()
            }
        }
    }

    func stopAlerting() {
        isAlerting = false
        timer?.invalidate()
        timer = nil
    }

    private func playTick() {
        NSSound.beep()
    }
}
