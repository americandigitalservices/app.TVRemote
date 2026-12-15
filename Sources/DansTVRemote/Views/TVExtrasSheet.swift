import SwiftUI

// MARK: - Contextual Extended TV Controls Sheet (Inputs, Channels, Numpad, Color Keys, Media)

struct TVExtrasSheet: View {
    @ObservedObject var controller: RemoteController
    @Environment(\.dismiss) private var dismiss

    @State private var lastPressed: String? = nil
    @State private var flashTask: Task<Void, Never>?

    private var device: TVDevice? { controller.connectedDevice }
    private var caps: TVCapabilities { controller.currentCapabilities }

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 8) {
                if let dev = device {
                    Image(systemName: dev.platform.symbolName)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.accentColor)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(dev.name)
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)
                        Text("\(dev.platform.displayName) Controls")
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                    }
                } else {
                    Text("TV Controls")
                        .font(.system(size: 13, weight: .semibold))
                }
                Spacer()
                Button("Done") { dismiss() }
                    .controlSize(.small)
                    #if os(iOS)
                    .buttonStyle(.bordered)
                    #endif
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            ScrollView {
                VStack(spacing: 14) {
                    // Inputs & HDMI Quick Switch
                    if caps.contains(.inputSource) {
                        sectionBlock("Inputs & Source") {
                            VStack(spacing: 8) {
                                HStack(spacing: 8) {
                                    actionPill(title: "Source", symbol: "rectangle.on.rectangle", command: "input_source")
                                    if caps.contains(.hdmiInputs) {
                                        actionPill(title: "TV", symbol: "antenna.radiowaves.left.and.right", command: "tv_tuner")
                                    }
                                }
                                if caps.contains(.hdmiInputs) {
                                    HStack(spacing: 6) {
                                        compactPill("HDMI 1", command: "hdmi1")
                                        compactPill("HDMI 2", command: "hdmi2")
                                        compactPill("HDMI 3", command: "hdmi3")
                                        compactPill("HDMI 4", command: "hdmi4")
                                    }
                                }
                            }
                        }
                    }

                    // TV Menu, Guide, Info, Captions, Exit
                    sectionBlock("TV Functions") {
                        VStack(spacing: 8) {
                            HStack(spacing: 8) {
                                actionPill(title: "Menu", symbol: "gearshape", command: "settings_menu")
                                actionPill(title: "Guide", symbol: "list.bullet.rectangle", command: "guide")
                                actionPill(title: "Info", symbol: "info.circle", command: "info")
                            }
                            HStack(spacing: 8) {
                                actionPill(title: "CC", symbol: "captions.bubble", command: "captions")
                                if device?.platform == .samsung {
                                    actionPill(title: "Tools", symbol: "wrench.and.screwdriver", command: "tools")
                                }
                                actionPill(title: "Exit", symbol: "xmark.circle", command: "exit")
                            }
                        }
                    }

                    // Channel Controls
                    if caps.contains(.channelControls) {
                        sectionBlock("Channels") {
                            HStack(spacing: 8) {
                                actionPill(title: "CH −", symbol: "chevron.down", command: "channel_down")
                                actionPill(title: "Prev CH", symbol: "arrow.uturn.backward", command: "channel_prev")
                                actionPill(title: "CH +", symbol: "chevron.up", command: "channel_up")
                            }
                        }
                    }

                    // Dedicated Playback Transport
                    sectionBlock("Playback") {
                        HStack(spacing: 6) {
                            iconPill(symbol: "backward.fill", help: "Rewind", command: "skip_backward")
                            iconPill(symbol: "play.fill", help: "Play", command: "play")
                            iconPill(symbol: "pause.fill", help: "Pause", command: "pause")
                            iconPill(symbol: "stop.fill", help: "Stop", command: "stop")
                            iconPill(symbol: "forward.fill", help: "Fast Forward", command: "skip_forward")
                        }
                    }

                    // Color Keys (A / B / C / D)
                    if caps.contains(.colorButtons) {
                        sectionBlock("Color Keys") {
                            HStack(spacing: 8) {
                                colorKeyButton(label: "A", color: Color(red: 0.90, green: 0.24, blue: 0.24), command: "color_red")
                                colorKeyButton(label: "B", color: Color(red: 0.22, green: 0.74, blue: 0.36), command: "color_green")
                                colorKeyButton(label: "C", color: Color(red: 0.92, green: 0.74, blue: 0.16), command: "color_yellow")
                                colorKeyButton(label: "D", color: Color(red: 0.24, green: 0.54, blue: 0.95), command: "color_blue")
                            }
                        }
                    }

                    // Number Pad
                    if caps.contains(.numberPad) {
                        sectionBlock("Number Pad") {
                            let rows: [[(label: String, cmd: String)]] = [
                                [("1", "num_1"), ("2", "num_2"), ("3", "num_3")],
                                [("4", "num_4"), ("5", "num_5"), ("6", "num_6")],
                                [("7", "num_7"), ("8", "num_8"), ("9", "num_9")],
                                [("−", "num_dash"), ("0", "num_0"), ("↵", "select")],
                            ]
                            VStack(spacing: 7) {
                                ForEach(0..<rows.count, id: \.self) { rowIdx in
                                    HStack(spacing: 7) {
                                        ForEach(rows[rowIdx], id: \.cmd) { key in
                                            numpadButton(label: key.label, command: key.cmd)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                .padding(16)
            }
        }
        #if os(macOS)
        .frame(width: 312, height: 520)
        #else
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        #endif
        .background(Color(red: 0.10, green: 0.10, blue: 0.12).ignoresSafeArea())
        .foregroundColor(.white)
        .environment(\.colorScheme, .dark)
        .onDisappear {
            flashTask?.cancel()
            flashTask = nil
        }
    }

    // MARK: - Subviews

    private func sectionBlock<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title.uppercased())
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(.secondary)
                .tracking(0.6)
            content()
        }
    }

    private func actionPill(title: String, symbol: String, command: String) -> some View {
        let active = lastPressed == command
        #if os(macOS)
        let h: CGFloat = 34
        #else
        let h: CGFloat = 40
        #endif
        return Button {
            send(command)
        } label: {
            HStack(spacing: 5) {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .semibold))
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .frame(height: h)
            .background(active ? Color.white.opacity(0.24) : Color.white.opacity(0.09))
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(Color.white.opacity(0.14), lineWidth: 0.75)
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func compactPill(_ title: String, command: String) -> some View {
        let active = lastPressed == command
        #if os(macOS)
        let h: CGFloat = 30
        #else
        let h: CGFloat = 36
        #endif
        return Button {
            send(command)
        } label: {
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .frame(maxWidth: .infinity)
                .frame(height: h)
                .background(active ? Color.white.opacity(0.24) : Color.white.opacity(0.08))
                .clipShape(Capsule())
                .overlay(Capsule().stroke(Color.white.opacity(0.13), lineWidth: 0.75))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func iconPill(symbol: String, help: String, command: String) -> some View {
        let active = lastPressed == command
        #if os(macOS)
        let h: CGFloat = 34
        #else
        let h: CGFloat = 40
        #endif
        return Button {
            send(command)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .frame(maxWidth: .infinity)
                .frame(height: h)
                .background(active ? Color.white.opacity(0.24) : Color.white.opacity(0.09))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color.white.opacity(0.14), lineWidth: 0.75)
                )
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .platformHelp(help)
    }

    private func colorKeyButton(label: String, color: Color, command: String) -> some View {
        let active = lastPressed == command
        #if os(macOS)
        let h: CGFloat = 28
        #else
        let h: CGFloat = 34
        #endif
        return Button {
            send(command)
        } label: {
            Text(label)
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(.white)
                .frame(maxWidth: .infinity)
                .frame(height: h)
                .background(color.opacity(active ? 1.0 : 0.78))
                .clipShape(Capsule())
                .overlay(Capsule().stroke(Color.white.opacity(0.22), lineWidth: 0.75))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func numpadButton(label: String, command: String) -> some View {
        let active = lastPressed == command
        #if os(macOS)
        let h: CGFloat = 36
        #else
        let h: CGFloat = 44
        #endif
        return Button {
            send(command)
        } label: {
            Text(label)
                .font(.system(size: 15, weight: .semibold, design: .rounded))
                .frame(maxWidth: .infinity)
                .frame(height: h)
                .background(active ? Color.white.opacity(0.26) : Color.white.opacity(0.09))
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color.white.opacity(0.14), lineWidth: 0.75)
                )
                .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func send(_ command: String) {
        controller.sendCommand(command)
        flashTask?.cancel()
        lastPressed = command
        flashTask = Task {
            try? await Task.sleep(nanoseconds: 160_000_000)
            guard !Task.isCancelled else { return }
            if lastPressed == command {
                lastPressed = nil
            }
        }
    }
}
