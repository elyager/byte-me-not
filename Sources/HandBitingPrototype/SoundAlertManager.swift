import AppKit
import AVFoundation
import Foundation

@MainActor
final class SoundAlertManager {
    private var audioEngine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    private var fallbackTimer: Timer?
    private(set) var isAlerting = false

    func startAlerting() {
        guard !isAlerting else { return }
        isAlerting = true

        if startContinuousAlarmEngine() {
            return
        }

        // Fallback if AVAudioEngine fails to initialize on this device.
        playFallbackSound()
        fallbackTimer = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.playFallbackSound()
            }
        }
    }

    func stopAlerting() {
        guard isAlerting else { return }
        isAlerting = false

        playerNode?.stop()
        audioEngine?.stop()
        audioEngine?.reset()
        playerNode = nil
        audioEngine = nil

        fallbackTimer?.invalidate()
        fallbackTimer = nil
    }

    private func startContinuousAlarmEngine() -> Bool {
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        let sampleRate: Double = 44_100

        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let buffer = makeAlarmBuffer(format: format, sampleRate: sampleRate) else {
            return false
        }

        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        engine.mainMixerNode.outputVolume = 1.0
        player.volume = 1.0

        do {
            try engine.start()
            player.scheduleBuffer(buffer, at: nil, options: .loops)
            player.play()
            audioEngine = engine
            playerNode = player
            return true
        } catch {
            engine.stop()
            return false
        }
    }

    /// Synthesizes a loud, continuous two-tone siren/alarm loop (0.6s cycle) that cuts clearly through laptop speakers.
    private func makeAlarmBuffer(format: AVAudioFormat, sampleRate: Double) -> AVAudioPCMBuffer? {
        let duration: Double = 0.60
        let frameCount = AVAudioFrameCount(sampleRate * duration)
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frameCount),
              let channelData = buffer.floatChannelData?[0] else {
            return nil
        }

        buffer.frameLength = frameCount
        let halfFrames = Int(frameCount) / 2
        let fadeSamples = Int(sampleRate * 0.008)

        for i in 0..<Int(frameCount) {
            let t = Double(i) / sampleRate
            // Alternate urgently between 880 Hz (A5) and 660 Hz (E5) with odd harmonics for loud clarity.
            let freq: Double = i < halfFrames ? 880.0 : 660.0
            let fundamental = sin(2.0 * .pi * freq * t)
            let harmonic3 = 0.35 * sin(2.0 * .pi * (freq * 3.0) * t)
            let harmonic5 = 0.15 * sin(2.0 * .pi * (freq * 5.0) * t)
            var sample = (fundamental + harmonic3 + harmonic5) * 0.72

            // Short envelope at segment boundaries to avoid harsh digital clicks.
            let localIndex = i < halfFrames ? i : (i - halfFrames)
            let segmentLength = i < halfFrames ? halfFrames : (Int(frameCount) - halfFrames)
            if localIndex < fadeSamples {
                sample *= Double(localIndex) / Double(fadeSamples)
            } else if localIndex > segmentLength - fadeSamples {
                sample *= Double(segmentLength - localIndex) / Double(fadeSamples)
            }

            channelData[i] = Float(max(-0.98, min(0.98, sample)))
        }

        return buffer
    }

    private func playFallbackSound() {
        if let sound = NSSound(named: NSSound.Name("Sosumi")) ?? NSSound(named: NSSound.Name("Basso")) {
            sound.volume = 1.0
            sound.play()
        } else {
            NSSound.beep()
        }
    }
}
