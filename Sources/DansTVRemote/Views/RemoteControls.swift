import SwiftUI

// MARK: - Tap/Hold Pill Button (e.g. TV/Home + Hold for Control Center)

struct HoldActionPillButton: View {
    let symbol: String
    let height: CGFloat
    var iconSize: CGFloat = 16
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
                .font(.system(size: iconSize, weight: .medium))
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
                                        PlatformHaptics.hold()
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
        .platformHelp(help)
    }
}

// MARK: - Power Button (Tap = Wake, Hold = Sleep)

struct PowerButton: View {
    let isConnected: Bool
    #if os(macOS)
    var diameter: CGFloat = 28
    #else
    var diameter: CGFloat = 34
    #endif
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
                .frame(width: diameter, height: diameter)

            Circle()
                .trim(from: 0, to: holdProgress)
                .stroke(Color.red.opacity(0.9), style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .frame(width: diameter - 2, height: diameter - 2)

            Image(systemName: "power")
                .font(.system(size: diameter >= 36 ? 15 : (diameter > 30 ? 14 : 12), weight: .semibold))
                .foregroundColor(iconColor)
        }
        .frame(width: diameter, height: diameter)
        .contentShape(Circle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let hitRect = CGRect(x: -6, y: -6, width: diameter + 12, height: diameter + 12)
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
                                PlatformHaptics.hold()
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
                    let hitRect = CGRect(x: -6, y: -6, width: diameter + 12, height: diameter + 12)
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
        .accessibilityHint("Tap to wake TV, hold to sleep")
        .accessibilityAddTraits(.isButton)
        .platformHelp("Power (Click = Wake, Hold = Sleep)")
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
