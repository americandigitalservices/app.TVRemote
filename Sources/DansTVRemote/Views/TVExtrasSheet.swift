import SwiftUI

// MARK: - Reusable Extended TV Controls Panel (macOS Side Drawer, iPhone TV Tab, iPad Column)

struct TVExtrasControlsView: View {
    @ObservedObject var controller: RemoteController
    var compact: Bool = false
    var showHeader: Bool = false
    var onClose: (() -> Void)? = nil

    @State private var lastPressed: String? = nil
    @State private var flashTask: Task<Void, Never>?

    private var device: TVDevice? { controller.connectedDevice }
    private var caps: TVCapabilities { controller.currentCapabilities }
    private var isNativeFireTV: Bool {
        device?.platform == .fireTV && device?.fireTVUseADB != true
    }

    var body: some View {
        VStack(spacing: 0) {
            if showHeader {
                HStack(spacing: 8) {
                    if let dev = device {
                        Image(systemName: dev.platform.symbolName)
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.accentColor)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("TV Controls")
                                .font(.system(size: 12, weight: .semibold))
                                .lineLimit(1)
                            Text(dev.platform.displayName)
                                .font(.system(size: 10))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                    } else {
                        Text("TV Controls")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    Spacer()
                    if let onClose {
                        Button {
                            onClose()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(.secondary)
                                .frame(width: 22, height: 22)
                                .background(Color.white.opacity(0.08))
                                .clipShape(Circle())
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .platformHelp("Hide Extended TV Controls")
                    }
                }
                .padding(.horizontal, compact ? 12 : 14)
                .padding(.top, compact ? 12 : 12)
                .padding(.bottom, 8)

                Divider()
                    .background(Color.white.opacity(0.08))
            }

            ScrollView(showsIndicators: !compact) {
                VStack(spacing: compact ? 11 : 13) {
                    // Inputs & HDMI Quick Switch
                    if caps.contains(.inputSource) {
                        sectionBlock("Inputs & Source") {
                            VStack(spacing: compact ? 6 : 8) {
                                HStack(spacing: compact ? 6 : 8) {
                                    actionPill(title: "Source", symbol: "rectangle.on.rectangle", command: "input_source")
                                    if caps.contains(.hdmiInputs) {
                                        actionPill(title: "TV", symbol: "antenna.radiowaves.left.and.right", command: "tv_tuner")
                                    }
                                }
                                if caps.contains(.hdmiInputs) {
                                    HStack(spacing: 5) {
                                        compactPill("HDMI 1", command: "hdmi1")
                                        compactPill("HDMI 2", command: "hdmi2")
                                        compactPill("HDMI 3", command: "hdmi3")
                                        compactPill("HDMI 4", command: "hdmi4")
                                    }
                                }
                            }
                        }
                    }

                    // TV Menu, Guide, Info, Captions, Tools, Exit
                    sectionBlock("TV Functions") {
                        VStack(spacing: compact ? 6 : 8) {
                            if isNativeFireTV {
                                HStack(spacing: compact ? 6 : 8) {
                                    actionPill(title: "Guide", symbol: "list.bullet.rectangle", command: "guide")
                                    actionPill(title: "Options", symbol: "ellipsis.circle", command: "info")
                                    actionPill(title: "Home", symbol: "house", command: "exit")
                                }
                            } else {
                                HStack(spacing: compact ? 6 : 8) {
                                    actionPill(title: "Menu", symbol: "gearshape", command: "settings_menu")
                                    actionPill(title: "Guide", symbol: "list.bullet.rectangle", command: "guide")
                                    actionPill(
                                        title: device?.platform == .roku ? "* Options" : "Info",
                                        symbol: device?.platform == .roku ? "asterisk.circle" : "info.circle",
                                        command: "info"
                                    )
                                }
                                HStack(spacing: compact ? 6 : 8) {
                                    actionPill(title: "CC", symbol: "captions.bubble", command: "captions")
                                    if device?.platform == .roku {
                                        actionPill(title: "Replay", symbol: "gobackward", command: "instant_replay")
                                    } else if device?.platform == .samsung {
                                        actionPill(title: "Tools", symbol: "wrench.and.screwdriver", command: "tools")
                                    }
                                    actionPill(title: "Search", symbol: "magnifyingglass", command: "search")
                                    actionPill(title: "Exit", symbol: "xmark.circle", command: "exit")
                                }
                                if device?.platform == .samsung || device?.platform == .lg || device?.platform == .sony {
                                    HStack(spacing: compact ? 6 : 8) {
                                        actionPill(title: "Aspect", symbol: "aspectratio", command: "aspect_ratio")
                                        if device?.platform == .samsung || device?.platform == .sony {
                                            actionPill(title: "Sleep", symbol: "moon.zzz", command: "sleep_timer")
                                        }
                                    }
                                }
                            }
                        }
                    }

                    // Channel Controls
                    if caps.contains(.channelControls) {
                        sectionBlock("Channels") {
                            HStack(spacing: compact ? 6 : 8) {
                                actionPill(title: "CH −", symbol: "chevron.down", command: "channel_down")
                                actionPill(title: "Prev CH", symbol: "arrow.uturn.backward", command: "channel_prev")
                                actionPill(title: "CH +", symbol: "chevron.up", command: "channel_up")
                            }
                        }
                    }

                    // Dedicated Playback Transport
                    sectionBlock("Playback") {
                        HStack(spacing: compact ? 5 : 6) {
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
                            HStack(spacing: compact ? 6 : 8) {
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
                            VStack(spacing: compact ? 5 : 7) {
                                ForEach(0..<rows.count, id: \.self) { rowIdx in
                                    HStack(spacing: compact ? 5 : 7) {
                                        ForEach(rows[rowIdx], id: \.cmd) { key in
                                            numpadButton(label: key.label, command: key.cmd)
                                        }
                                    }
                                }
                            }
                        }
                    }
                    if isNativeFireTV {
                        Text("Settings, Inputs, Channels & CC require ADB Debugging on Fire TV.")
                            .font(.system(size: compact ? 9 : 10))
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.top, 2)
                    }
                }
                .padding(.horizontal, compact ? 12 : 4)
                .padding(.vertical, compact ? 10 : 8)
            }
        }
        .onDisappear {
            flashTask?.cancel()
            flashTask = nil
        }
    }

    // MARK: - Subviews

    private func sectionBlock<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: compact ? 5 : 7) {
            Text(title.uppercased())
                .font(.system(size: compact ? 9 : 10, weight: .semibold))
                .foregroundColor(.secondary)
                .tracking(0.6)
            content()
        }
    }

    private func actionPill(title: String, symbol: String, command: String) -> some View {
        let active = lastPressed == command
        let h: CGFloat = compact ? 30 : 38
        return Button {
            send(command)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: symbol)
                    .font(.system(size: compact ? 10 : 11, weight: .semibold))
                Text(title)
                    .font(.system(size: compact ? 10 : 11, weight: .semibold))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .frame(height: h)
            .background(active ? Color.white.opacity(0.24) : Color.white.opacity(0.09))
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(Color.white.opacity(0.14), lineWidth: 0.75)
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func compactPill(_ title: String, command: String) -> some View {
        let active = lastPressed == command
        let h: CGFloat = compact ? 26 : 34
        return Button {
            send(command)
        } label: {
            Text(title)
                .font(.system(size: compact ? 9 : 10, weight: .semibold))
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
        let h: CGFloat = compact ? 30 : 38
        return Button {
            send(command)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: compact ? 11 : 13, weight: .medium))
                .frame(maxWidth: .infinity)
                .frame(height: h)
                .background(active ? Color.white.opacity(0.24) : Color.white.opacity(0.09))
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .stroke(Color.white.opacity(0.14), lineWidth: 0.75)
                )
                .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .platformHelp(help)
    }

    private func colorKeyButton(label: String, color: Color, command: String) -> some View {
        let active = lastPressed == command
        let h: CGFloat = compact ? 24 : 32
        return Button {
            send(command)
        } label: {
            Text(label)
                .font(.system(size: compact ? 10 : 11, weight: .bold))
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
        let h: CGFloat = compact ? 30 : 42
        return Button {
            send(command)
        } label: {
            Text(label)
                .font(.system(size: compact ? 13 : 15, weight: .semibold, design: .rounded))
                .frame(maxWidth: .infinity)
                .frame(height: h)
                .background(active ? Color.white.opacity(0.26) : Color.white.opacity(0.09))
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .stroke(Color.white.opacity(0.14), lineWidth: 0.75)
                )
                .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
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

// MARK: - Pinned Compact Navigation + Volume Strip (iPhone TV Tab)

struct CompactNavVolumeStrip: View {
    @ObservedObject var controller: RemoteController

    @State private var lastPressed: String? = nil
    @State private var flashTask: Task<Void, Never>?

    var body: some View {
        HStack(spacing: 10) {
            // Compact D-pad + OK (supports tap on directions & center)
            ZStack {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [Color.white.opacity(0.11), Color.white.opacity(0.05)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )
                    .overlay(Circle().stroke(Color.white.opacity(0.18), lineWidth: 0.75))

                VStack(spacing: 0) {
                    miniDirButton("chevron.up", cmd: "up", w: 46, h: 31)
                    HStack(spacing: 0) {
                        miniDirButton("chevron.left", cmd: "left", w: 31, h: 46)
                        Button {
                            send("select")
                        } label: {
                            Circle()
                                .fill(lastPressed == "select" ? Color.white.opacity(0.30) : Color(red: 0.12, green: 0.12, blue: 0.15))
                                .frame(width: 44, height: 44)
                                .overlay(
                                    Text("OK")
                                        .font(.system(size: 11, weight: .bold))
                                        .foregroundColor(.white.opacity(0.85))
                                )
                                .overlay(Circle().stroke(Color.white.opacity(0.18), lineWidth: 0.75))
                        }
                        .buttonStyle(.plain)
                        miniDirButton("chevron.right", cmd: "right", w: 31, h: 46)
                    }
                    miniDirButton("chevron.down", cmd: "down", w: 46, h: 31)
                }
            }
            .frame(width: 106, height: 106)

            // Back / Home / Play-Pause / Mute 2x2 grid
            VStack(spacing: 8) {
                HStack(spacing: 8) {
                    quickPill(symbol: "chevron.backward", cmd: "menu")
                    quickPill(symbol: "tv", cmd: "home")
                }
                HStack(spacing: 8) {
                    quickPill(symbol: "playpause.fill", cmd: "play_pause")
                    quickPill(symbol: "speaker.slash.fill", cmd: "mute", isMute: true)
                }
            }
            .frame(maxWidth: .infinity)

            // Compact vertical Volume rocker
            VStack(spacing: 0) {
                Button {
                    send("volume_up")
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 46, height: 48)
                        .background(lastPressed == "volume_up" ? Color.white.opacity(0.24) : Color.clear)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                Rectangle()
                    .fill(Color.white.opacity(0.14))
                    .frame(width: 28, height: 1)

                Button {
                    send("volume_down")
                } label: {
                    Image(systemName: "minus")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 46, height: 48)
                        .background(lastPressed == "volume_down" ? Color.white.opacity(0.24) : Color.clear)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .frame(width: 46, height: 97)
            .background(Color.white.opacity(0.09))
            .clipShape(Capsule())
            .overlay(Capsule().stroke(Color.white.opacity(0.14), lineWidth: 0.75))
        }
        .padding(10)
        .background(Color.white.opacity(0.05))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.white.opacity(0.09), lineWidth: 0.75)
        )
        .onDisappear {
            flashTask?.cancel()
            flashTask = nil
        }
    }

    private func miniDirButton(_ symbol: String, cmd: String, w: CGFloat, h: CGFloat) -> some View {
        Button {
            send(cmd)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .bold))
                .foregroundColor(lastPressed == cmd ? .white : .white.opacity(0.55))
                .frame(width: w, height: h)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func quickPill(symbol: String, cmd: String, isMute: Bool = false) -> some View {
        Button {
            if isMute {
                controller.toggleMute()
                flash(cmd)
            } else {
                send(cmd)
            }
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(lastPressed == cmd ? Color.white.opacity(0.24) : Color.white.opacity(0.09))
                .clipShape(Capsule())
                .overlay(Capsule().stroke(Color.white.opacity(0.14), lineWidth: 0.75))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    private func send(_ cmd: String) {
        controller.sendCommand(cmd)
        flash(cmd)
    }

    private func flash(_ cmd: String) {
        flashTask?.cancel()
        lastPressed = cmd
        flashTask = Task {
            try? await Task.sleep(nanoseconds: 160_000_000)
            guard !Task.isCancelled else { return }
            if lastPressed == cmd {
                lastPressed = nil
            }
        }
    }
}
