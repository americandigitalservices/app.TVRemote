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

    @State private var hoveredSide: Side? = nil
    @State private var flashedSide: Side? = nil
    @State private var flashTask: Task<Void, Never>?

    private enum Side {
        case on
        case off
    }

    private var pillWidth: CGFloat {
        max(diameter * 2.35, 68)
    }

    private var borderTint: Color {
        switch flashedSide {
        case .on: return Color.green.opacity(0.85)
        case .off: return Color.red.opacity(0.85)
        case nil: return Color.white.opacity(0.14)
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            // Left half: Wake / Power On
            Button {
                PlatformHaptics.tap()
                triggerFlash(.on)
                onWake()
            } label: {
                HStack(spacing: 2) {
                    Image(systemName: "power")
                        .font(.system(size: diameter >= 36 ? 11 : 10, weight: .bold))
                    Text("On")
                        .font(.system(size: diameter >= 36 ? 11 : 10, weight: .semibold))
                }
                .foregroundColor(onForeground)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(onBackground)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                hoveredSide = hovering ? .on : (hoveredSide == .on ? nil : hoveredSide)
            }
            .accessibilityLabel("Power On")
            .platformHelp("Wake / Power On TV")

            Rectangle()
                .fill(Color.white.opacity(0.14))
                .frame(width: 1, height: diameter * 0.56)

            // Right half: Sleep / Power Off
            Button {
                PlatformHaptics.hold()
                triggerFlash(.off)
                onSleep()
            } label: {
                HStack(spacing: 2) {
                    Image(systemName: "power")
                        .font(.system(size: diameter >= 36 ? 11 : 10, weight: .bold))
                    Text("Off")
                        .font(.system(size: diameter >= 36 ? 11 : 10, weight: .semibold))
                }
                .foregroundColor(offForeground)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(offBackground)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hovering in
                hoveredSide = hovering ? .off : (hoveredSide == .off ? nil : hoveredSide)
            }
            .accessibilityLabel("Power Off")
            .platformHelp("Sleep / Power Off TV")
        }
        .frame(width: pillWidth, height: diameter)
        .background(Color.white.opacity(0.08))
        .clipShape(Capsule())
        .overlay(
            Capsule()
                .stroke(borderTint, lineWidth: flashedSide != nil ? 1.5 : 1)
        )
        .animation(.easeOut(duration: 0.16), value: flashedSide)
        .onDisappear {
            flashTask?.cancel()
            flashTask = nil
        }
    }

    private var onForeground: Color {
        if flashedSide == .on { return .white }
        return isConnected ? Color(red: 0.35, green: 0.90, blue: 0.55) : .secondary
    }

    private var offForeground: Color {
        if flashedSide == .off { return .white }
        return isConnected ? Color(red: 0.98, green: 0.48, blue: 0.48) : .secondary
    }

    private var onBackground: Color {
        if flashedSide == .on { return Color.green.opacity(0.55) }
        if hoveredSide == .on { return Color.green.opacity(0.18) }
        return Color.clear
    }

    private var offBackground: Color {
        if flashedSide == .off { return Color.red.opacity(0.55) }
        if hoveredSide == .off { return Color.red.opacity(0.18) }
        return Color.clear
    }

    private func triggerFlash(_ side: Side) {
        flashTask?.cancel()
        flashedSide = side
        flashTask = Task {
            try? await Task.sleep(nanoseconds: 550_000_000)
            guard !Task.isCancelled else { return }
            if flashedSide == side {
                flashedSide = nil
            }
        }
    }
}
