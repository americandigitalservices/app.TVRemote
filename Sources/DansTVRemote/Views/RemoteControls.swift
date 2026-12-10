import SwiftUI
import AppKit

// MARK: - Tap/Hold Pill Button (e.g. TV/Home + Hold for Control Center)

struct HoldActionPillButton: View {
    let symbol: String
    let height: CGFloat
    let highlighted: Bool
    let help: String
    let onTap: () -> Void
    let onHold: () -> Void

    private let holdDuration: TimeInterval = 0.6

    @State private var isPressing = false
    @State private var isHovered = false
    @State private var draggedOutside = false
    @State private var didHold = false
    @State private var holdTask: Task<Void, Never>?

    var body: some View {
        GeometryReader { geo in
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .medium))
                .frame(width: geo.size.width, height: geo.size.height)
                .background(
                    (highlighted || isPressing)
                        ? Color.white.opacity(0.24)
                        : Color.white.opacity(isHovered ? 0.14 : 0.09)
                )
                .clipShape(Capsule())
                .overlay(
                    Capsule()
                        .stroke(Color.white.opacity(isHovered ? 0.22 : 0.14), lineWidth: 0.75)
                )
                .contentShape(Capsule())
                .onHover { isHovered = $0 }
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let hitRect = CGRect(x: -6, y: -6, width: geo.size.width + 12, height: geo.size.height + 12)
                            let inside = hitRect.contains(value.location)

                            if !isPressing {
                                guard inside else { return }
                                isPressing = true
                                draggedOutside = false
                                didHold = false
                                holdTask?.cancel()
                                holdTask = Task {
                                    try? await Task.sleep(nanoseconds: UInt64(holdDuration * 1_000_000_000))
                                    guard !Task.isCancelled else { return }
                                    await MainActor.run {
                                        didHold = true
                                        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
                                        onHold()
                                    }
                                }
                            } else if !inside && !draggedOutside && !didHold {
                                draggedOutside = true
                                holdTask?.cancel()
                                holdTask = nil
                            }
                        }
                        .onEnded { value in
                            holdTask?.cancel()
                            holdTask = nil
                            let hitRect = CGRect(x: -6, y: -6, width: geo.size.width + 12, height: geo.size.height + 12)
                            let inside = hitRect.contains(value.location)

                            if isPressing && !didHold && !draggedOutside && inside {
                                onTap()
                            }
                            isPressing = false
                            draggedOutside = false
                        }
                )
        }
        .frame(maxWidth: .infinity)
        .frame(height: height)
        .onDisappear {
            holdTask?.cancel()
            holdTask = nil
        }
        .help(help)
    }
}

// MARK: - Power Button (Tap = Wake, Hold = Sleep)

struct PowerButton: View {
    let isConnected: Bool
    let onWake: () -> Void
    let onSleep: () -> Void

    private let holdDuration: TimeInterval = 0.65

    @State private var isPressing = false
    @State private var isHovered = false
    @State private var draggedOutside = false
    @State private var didTriggerSleep = false
    @State private var holdProgress: CGFloat = 0
    @State private var feedbackColor: Color? = nil
    @State private var holdTask: Task<Void, Never>?
    @State private var flashTask: Task<Void, Never>?

    var body: some View {
        ZStack {
            Circle()
                .fill(feedbackColor?.opacity(0.28) ?? Color.white.opacity(isPressing ? 0.18 : (isHovered ? 0.14 : 0.08)))
                .frame(width: 28, height: 28)

            Circle()
                .trim(from: 0, to: holdProgress)
                .stroke(Color.red.opacity(0.9), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .frame(width: 26, height: 26)

            Image(systemName: "power")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(iconColor)
        }
        .frame(width: 28, height: 28)
        .contentShape(Circle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let hitRect = CGRect(x: -6, y: -6, width: 40, height: 40)
                    let inside = hitRect.contains(value.location)

                    if !isPressing {
                        guard inside else { return }
                        isPressing = true
                        draggedOutside = false
                        didTriggerSleep = false
                        withAnimation(.linear(duration: holdDuration)) {
                            holdProgress = 1.0
                        }
                        holdTask?.cancel()
                        holdTask = Task {
                            try? await Task.sleep(nanoseconds: UInt64(holdDuration * 1_000_000_000))
                            guard !Task.isCancelled else { return }
                            await MainActor.run {
                                didTriggerSleep = true
                                NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
                                flash(.red)
                                onSleep()
                            }
                        }
                    } else if !inside && !draggedOutside && !didTriggerSleep {
                        draggedOutside = true
                        holdTask?.cancel()
                        holdTask = nil
                        withAnimation(.easeOut(duration: 0.12)) {
                            holdProgress = 0
                        }
                    }
                }
                .onEnded { value in
                    holdTask?.cancel()
                    holdTask = nil
                    let hitRect = CGRect(x: -6, y: -6, width: 40, height: 40)
                    let inside = hitRect.contains(value.location)

                    if isPressing && !didTriggerSleep && !draggedOutside && inside {
                        flash(.green)
                        onWake()
                    }

                    isPressing = false
                    draggedOutside = false
                    withAnimation(.easeOut(duration: 0.15)) {
                        holdProgress = 0
                    }
                }
        )
        .onHover { isHovered = $0 }
        .onDisappear {
            holdTask?.cancel()
            holdTask = nil
            flashTask?.cancel()
            flashTask = nil
        }
        .accessibilityElement()
        .accessibilityLabel("Power")
        .accessibilityHint("Click to wake Apple TV, hold to sleep")
        .accessibilityAddTraits(.isButton)
        .help("Power (Click = Wake, Hold = Sleep)")
    }

    private var iconColor: Color {
        if let feedbackColor { return feedbackColor }
        return isConnected ? .white : .secondary
    }

    private func flash(_ color: Color) {
        flashTask?.cancel()
        feedbackColor = color
        flashTask = Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            if feedbackColor == color {
                feedbackColor = nil
            }
        }
    }
}
