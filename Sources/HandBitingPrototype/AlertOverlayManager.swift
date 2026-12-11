import AppKit
import Observation
import SwiftUI

@MainActor
@Observable
private final class AlertOverlayState {
    var reason: AlertReason = .handBiting
}

@MainActor
final class AlertOverlayManager {
    private var overlayWindows: [NSWindow] = []
    private let overlayState = AlertOverlayState()
    private(set) var isShowing = false

    func show(reason: AlertReason = .handBiting) {
        overlayState.reason = reason
        guard !isShowing else { return }
        isShowing = true

        let screens = NSScreen.screens
        guard !screens.isEmpty else { return }

        let state = overlayState
        overlayWindows = screens.map { screen in
            let window = AlertBlockingWindow(
                contentRect: screen.frame,
                styleMask: [.borderless],
                backing: .buffered,
                defer: false,
                screen: screen
            )
            window.setFrame(screen.frame, display: true)
            window.level = .screenSaver
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
            window.ignoresMouseEvents = false
            window.isMovable = false
            window.hidesOnDeactivate = false
            window.contentView = NSHostingView(rootView: AlertOverlayView(state: state))
            window.orderFrontRegardless()
            return window
        }

        // Bring the primary overlay to the front so it immediately interrupts whatever app is active.
        NSApp.activate(ignoringOtherApps: true)
        overlayWindows.first?.makeKeyAndOrderFront(nil)
    }

    func hide() {
        guard isShowing || !overlayWindows.isEmpty else { return }
        isShowing = false

        for window in overlayWindows {
            window.orderOut(nil)
            window.contentView = nil
        }
        overlayWindows.removeAll()
    }
}

private final class AlertBlockingWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

private struct AlertOverlayView: View {
    let state: AlertOverlayState
    @State private var pulse = false

    private var iconName: String {
        switch state.reason {
        case .handBiting, .handBitingAndTooClose:
            return "hand.raised.fill"
        case .tooClose:
            return "exclamationmark.triangle.fill"
        }
    }

    private var titleText: String {
        switch state.reason {
        case .handBiting:
            return "STOP BITING YOUR HAND!"
        case .tooClose:
            return "YOU'RE TOO CLOSE TO THE SCREEN!"
        case .handBitingAndTooClose:
            return "STOP BITING & MOVE BACK!"
        }
    }

    private var subtitleText: String {
        switch state.reason {
        case .handBiting:
            return "Move your hand away from your mouth to dismiss"
        case .tooClose:
            return "Move back from the screen to dismiss"
        case .handBitingAndTooClose:
            return "Move your hand away and back up from the screen to dismiss"
        }
    }

    var body: some View {
        ZStack {
            Color.red
                .opacity(pulse ? 0.88 : 0.72)
                .ignoresSafeArea()

            VStack(spacing: 28) {
                Image(systemName: iconName)
                    .font(.system(size: 110, weight: .black))
                    .foregroundStyle(.white)
                    .scaleEffect(pulse ? 1.08 : 0.96)

                Text(titleText)
                    .font(.system(size: 72, weight: .black, design: .rounded))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .shadow(color: .black.opacity(0.45), radius: 12, y: 4)

                Text(subtitleText)
                    .font(.system(size: 30, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.95))
                    .multilineTextAlignment(.center)
            }
            .padding(56)
            .background(
                RoundedRectangle(cornerRadius: 32, style: .continuous)
                    .fill(.black.opacity(0.45))
                    .overlay(
                        RoundedRectangle(cornerRadius: 32, style: .continuous)
                            .strokeBorder(.white.opacity(0.85), lineWidth: 4)
                    )
            )
            .padding(48)
        }
        .onAppear {
            withAnimation(.easeInOut(duration: 0.45).repeatForever(autoreverses: true)) {
                pulse = true
            }
        }
    }
}
