import SwiftUI
import AppKit
import UniformTypeIdentifiers

enum RemoteTab: String, CaseIterable {
    case remote = "Remote"
    case apps = "Apps"
}

struct RemoteView: View {
    @ObservedObject var controller: RemoteController
    var isFloatingWindow: Bool = false
    var onToggleFloating: (() -> Void)? = nil

    @State private var selectedTab: RemoteTab = .remote
    @State private var showDevicePicker = false
    @State private var showKeyboardBar = false
    @State private var showShortcutsSheet = false
    @State private var textInput = ""
    @State private var manualIP = ""
    @State private var pinInput = ""
    @State private var appSearch = ""
    @State private var draggingAppId: String?
    @State private var lastFeedback: String? = nil
    @State private var feedbackTask: Task<Void, Never>?
    @State private var scrubbingPosition: Double? = nil
    @State private var hoveredControl: String? = nil
    @State private var isDraggingTouchpad = false
    @State private var isScrollingTouchpad = false
    @State private var isHoveringClickpad = false
    @FocusState private var isTextFieldFocused: Bool

    var body: some View {
        VStack(spacing: 10) {
            headerBar
            tabPicker

            if selectedTab == .remote {
                nowPlayingPanel
                siriClickpadArea
                siriButtonMatrix
                if showKeyboardBar {
                    keyboardInputBar
                }
                remoteUtilityRow
            } else {
                appGridSection
            }

            footerBar
        }
        .padding(14)
        .frame(width: 292)
        .background(Color(red: 0.09, green: 0.09, blue: 0.11))
        .background(
            RemoteWindowAnchor(
                controller: controller,
                isRemoteTab: selectedTab == .remote,
                isTextFieldFocused: isTextFieldFocused,
                isDevicePickerOpen: showDevicePicker,
                onFeedback: { action in
                    flashFeedback(action)
                },
                onToggleKeyboardBar: {
                    showKeyboardBar.toggle()
                    if showKeyboardBar {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                            isTextFieldFocused = true
                        }
                    } else {
                        textInput = ""
                        controller.resetLiveText()
                    }
                },
                onUnfocusTextField: {
                    isTextFieldFocused = false
                }
            )
        )
        .foregroundColor(.white)
        .environment(\.colorScheme, .dark)
        .onChange(of: controller.isKeyboardFocusedOnTV) { _, focused in
            if focused && !showKeyboardBar {
                showKeyboardBar = true
            }
        }
        .sheet(isPresented: $controller.isPairingInProgress) {
            pairingSheet
        }
        .sheet(isPresented: $showShortcutsSheet) {
            KeyboardShortcutsSheet()
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 8) {
            Button {
                showDevicePicker.toggle()
            } label: {
                HStack(spacing: 6) {
                    if controller.isConnecting {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.75)
                            .frame(width: 8, height: 8)
                    } else {
                        Circle()
                            .fill(controller.connectedDevice != nil ? Color.green : Color.orange)
                            .frame(width: 8, height: 8)
                    }
                    Text(controller.connectedDevice?.name ?? "Select Apple TV")
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundColor(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Color.white.opacity(0.08))
                .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .popover(isPresented: $showDevicePicker, arrowEdge: .bottom) {
                devicePickerPopover
            }

            Spacer(minLength: 4)

            HStack(spacing: 6) {
                PowerButton(
                    isConnected: controller.connectedDevice != nil,
                    onWake: { controller.sendCommand("turn_on") },
                    onSleep: { controller.sendCommand("turn_off") }
                )

                if let onToggleFloating {
                    Button {
                        onToggleFloating()
                    } label: {
                        Image(systemName: isFloatingWindow ? "menubar.arrow.up.rectangle" : "pip.enter")
                            .font(.system(size: 13))
                            .frame(width: 28, height: 28)
                            .background(Color.white.opacity(0.08))
                            .clipShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help(isFloatingWindow ? "Close Floating Remote" : "Pop Out Floating Remote (⌥⌘T)")
                }

                Menu {
                    Button("Wake Apple TV") { controller.sendCommand("turn_on") }
                    Button("Sleep Apple TV") { controller.sendCommand("turn_off") }
                    Divider()
                    Toggle("Launch at Login", isOn: Binding(
                        get: { controller.launchAtLogin },
                        set: { controller.setLaunchAtLogin($0) }
                    ))
                    Toggle("Global Hotkey (⌥⌘T)", isOn: Binding(
                        get: { controller.globalHotkeyEnabled },
                        set: { controller.setGlobalHotkeyEnabled($0) }
                    ))
                    Toggle("Hardware Media Keys", isOn: Binding(
                        get: { controller.hardwareMediaKeysEnabled },
                        set: { controller.setHardwareMediaKeysEnabled($0) }
                    ))
                    if controller.hardwareMediaKeysEnabled && !controller.isAccessibilityGranted {
                        Button("Grant Accessibility Permission...") {
                            controller.requestAccessibilityForMediaKeys()
                        }
                    }
                    Menu("Clickpad Scroll Speed") {
                        ForEach(ScrollSpeed.allCases) { speed in
                            Button {
                                controller.setScrollSpeed(speed)
                            } label: {
                                if controller.scrollSpeed == speed {
                                    Label(speed.rawValue, systemImage: "checkmark")
                                } else {
                                    Text(speed.rawValue)
                                }
                            }
                        }
                    }
                    Button("Keyboard Shortcuts...") {
                        showShortcutsSheet = true
                    }
                    if let dev = controller.connectedDevice {
                        Divider()
                        Button("Unpair \(dev.name)", role: .destructive) {
                            Task { await controller.unpair(device: dev) }
                        }
                    }
                    Divider()
                    Button("Quit Dan's TV Remote") {
                        controller.shutdown()
                        NSApplication.shared.terminate(nil)
                    }
                } label: {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 12, weight: .semibold))
                            .frame(width: 28, height: 28)
                            .background(Color.white.opacity(0.08))
                            .clipShape(Circle())
                        if controller.hardwareMediaKeysEnabled && !controller.isAccessibilityGranted {
                            Circle()
                                .fill(Color.orange)
                                .frame(width: 7, height: 7)
                                .offset(x: -1, y: 1)
                        }
                    }
                }
                .menuStyle(.borderlessButton)
                .frame(width: 28, height: 28)
                .help("Power & Settings")
            }
        }
    }

    // MARK: - Remote / Apps Tab Picker

    private var tabPicker: some View {
        HStack(spacing: 4) {
            ForEach(RemoteTab.allCases, id: \.self) { tab in
                Button {
                    selectedTab = tab
                    if tab == .apps && controller.apps.isEmpty {
                        Task { await controller.fetchApps() }
                    }
                } label: {
                    Text(tab.rawValue)
                        .font(.system(size: 11, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .background(selectedTab == tab ? Color.white.opacity(0.16) : Color.clear)
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(3)
        .background(Color.white.opacity(0.06))
        .clipShape(Capsule())
    }

    // MARK: - Now Playing / Playback Status Panel

    private var nowPlayingPanel: some View {
        let np = controller.nowPlaying
        let trimmedTitle = np?.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = (trimmedTitle?.isEmpty == false) ? trimmedTitle : nil
        let trimmedArtist = np?.artist?.trimmingCharacters(in: .whitespacesAndNewlines)
        let artist = (trimmedArtist?.isEmpty == false) ? trimmedArtist : nil
        let trimmedApp = np?.appName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let appName = (trimmedApp?.isEmpty == false) ? trimmedApp : nil
        let rawState = np?.deviceState
        let isActivelyPlaying = (rawState == "Playing" || rawState == "Paused" || rawState == "Loading" || rawState == "Seeking")

        return VStack(spacing: 6) {
            if controller.connectedDevice == nil {
                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.white.opacity(0.05))
                        .frame(width: 42, height: 42)
                        .overlay(
                            Image(systemName: "tv.slash")
                                .font(.system(size: 16))
                                .foregroundColor(.secondary.opacity(0.75))
                        )

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Not Connected")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.white.opacity(0.7))
                            .lineLimit(1)
                        Text("Select an Apple TV above")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }

                    Spacer()

                    statusBadge(text: "Offline", dotColor: .orange.opacity(0.85), muted: true)
                }
            } else if let np, isActivelyPlaying {
                let displayTitle = title ?? appName ?? "Now Playing"
                let displaySubtitle: String? = {
                    if let artist, artist != displayTitle { return artist }
                    if let appName, appName != displayTitle { return appName }
                    return nil
                }()

                HStack(spacing: 10) {
                    Button {
                        controller.sendCommand("play_pause")
                        flashFeedback("playPause")
                    } label: {
                        NowPlayingArtworkView(np: np, iconLoader: controller.iconLoader)
                    }
                    .buttonStyle(.plain)
                    .help("Click to Play/Pause")

                    VStack(alignment: .leading, spacing: 2) {
                        Text(displayTitle)
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(1)
                        if let displaySubtitle {
                            Text(displaySubtitle)
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                    }

                    Spacer()

                    if let state = rawState {
                        statusBadge(
                            text: state,
                            dotColor: state == "Playing" ? .green : (state == "Paused" ? .orange.opacity(0.85) : .white.opacity(0.6)),
                            muted: false
                        )
                    }
                }

                if let total = np.totalTime, total > 0 {
                    let displayedPos = scrubbingPosition ?? Double(min(np.position ?? 0, total))
                    VStack(spacing: 2) {
                        Slider(
                            value: Binding(
                                get: { displayedPos },
                                set: { scrubbingPosition = $0 }
                            ),
                            in: 0...Double(total),
                            onEditingChanged: { editing in
                                if !editing {
                                    if let target = scrubbingPosition {
                                        controller.seek(to: Int(target.rounded()))
                                    }
                                    scrubbingPosition = nil
                                }
                            }
                        )
                        .controlSize(.mini)
                        HStack {
                            Text(formatTime(Int(displayedPos.rounded())))
                            Spacer()
                            Text(formatTime(total))
                        }
                        .font(.system(size: 9, design: .monospaced))
                        .foregroundColor(.secondary)
                    }
                }
            } else {
                // Connected, nothing actively playing (either idle on Home or idle inside an app)
                HStack(spacing: 10) {
                    if let np, np.appId != nil {
                        NowPlayingArtworkView(np: np, iconLoader: controller.iconLoader)
                            .opacity(0.8)
                    } else {
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(Color.white.opacity(0.06))
                            .frame(width: 42, height: 42)
                            .overlay(
                                Image(systemName: "appletv.fill")
                                    .font(.system(size: 17))
                                    .foregroundColor(.white.opacity(0.35))
                            )
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Nothing Playing")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.white.opacity(0.7))
                            .lineLimit(1)
                        Text(appName ?? (controller.isAirPlayConnected ? "Apple TV is idle" : "Remote ready"))
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }

                    Spacer()

                    statusBadge(text: "Idle", dotColor: nil, muted: true)
                }
            }
        }
        .padding(10)
        .background(Color.white.opacity(isActivelyPlaying ? 0.07 : 0.045))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.white.opacity(isActivelyPlaying ? 0.10 : 0.06), lineWidth: 0.75)
        )
    }

    private func statusBadge(text: String, dotColor: Color?, muted: Bool) -> some View {
        HStack(spacing: 4) {
            if let dotColor {
                Circle()
                    .fill(dotColor)
                    .frame(width: 5, height: 5)
            }
            Text(text)
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(muted ? .secondary : .white.opacity(0.9))
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(Color.white.opacity(muted ? 0.06 : 0.11))
        .clipShape(Capsule())
    }

    private func formatTime(_ seconds: Int) -> String {
        let m = seconds / 60
        let s = seconds % 60
        return String(format: "%d:%02d", m, s)
    }

    // MARK: - Siri Remote Circular Clickpad (60Hz Touchpad + D-Pad Ring)

    private var siriClickpadArea: some View {
        let diameter: CGFloat = 220
        let centerDiameter: CGFloat = 94
        let armDepth: CGFloat = (diameter - centerDiameter) / 2
        let isTouchActive = isDraggingTouchpad || isScrollingTouchpad

        return ZStack {
            // Outer circular anodized clickpad ring
            Circle()
                .fill(
                    LinearGradient(
                        colors: [Color.white.opacity(0.11), Color.white.opacity(0.05)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .overlay(
                    Circle()
                        .stroke(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(isTouchActive ? 0.36 : (isHoveringClickpad ? 0.27 : 0.20)),
                                    Color.white.opacity(isTouchActive ? 0.18 : 0.07)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 1
                        )
                )
                .shadow(color: .black.opacity(0.35), radius: 6, y: 3)
                .contentShape(Circle())
                .gesture(
                    DragGesture(minimumDistance: 8)
                        .onChanged { value in
                            if !isDraggingTouchpad {
                                isDraggingTouchpad = true
                                controller.touchBegan()
                            }
                            let tr = CGPoint(x: value.translation.width, y: value.translation.height)
                            controller.touchMoved(translation: tr, surfaceSize: CGSize(width: diameter, height: diameter))
                        }
                        .onEnded { value in
                            isDraggingTouchpad = false
                            let tr = CGPoint(x: value.translation.width, y: value.translation.height)
                            let vel = CGPoint(x: value.velocity.width, y: value.velocity.height)
                            controller.touchEnded(translation: tr, velocity: vel, surfaceSize: CGSize(width: diameter, height: diameter))
                        }
                )

            // Directional click ring + recessed center Select button
            VStack(spacing: 0) {
                ringDirectionButton(symbol: "chevron.up", action: "up", width: 88, height: armDepth)
                HStack(spacing: 0) {
                    ringDirectionButton(symbol: "chevron.left", action: "left", width: armDepth, height: 88)
                    Button {
                        triggerDirection("select")
                    } label: {
                        Circle()
                            .fill(
                                lastFeedback == "select"
                                    ? Color.white.opacity(0.28)
                                    : Color(red: 0.12, green: 0.12, blue: 0.15)
                            )
                            .frame(width: centerDiameter, height: centerDiameter)
                            .overlay(
                                Circle()
                                    .stroke(
                                        LinearGradient(
                                            colors: [Color.white.opacity(0.18), Color.white.opacity(0.06)],
                                            startPoint: .top,
                                            endPoint: .bottom
                                        ),
                                        lineWidth: 1
                                    )
                            )
                    }
                    .buttonStyle(.plain)
                    .help("Select (Return)")
                    ringDirectionButton(symbol: "chevron.right", action: "right", width: armDepth, height: 88)
                }
                ringDirectionButton(symbol: "chevron.down", action: "down", width: 88, height: armDepth)
            }
        }
        .background(
            ClickpadScrollMonitor(
                isEnabled: selectedTab == .remote && !controller.isPairingInProgress && !showDevicePicker && !isDraggingTouchpad,
                onScroll: { event in
                    if event.phase == .began || event.phase == .changed {
                        isScrollingTouchpad = true
                    } else if event.phase == .ended || event.phase == .cancelled {
                        isScrollingTouchpad = false
                    }
                    return controller.handleClickpadScroll(event)
                },
                onTeardown: {
                    isScrollingTouchpad = false
                    controller.scrollTouchEnded()
                }
            )
        )
        .frame(width: diameter, height: diameter)
        .onHover { hovering in
            isHoveringClickpad = hovering
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 2)
    }

    private func ringDirectionButton(symbol: String, action: String, width: CGFloat, height: CGFloat) -> some View {
        let isActive = lastFeedback == action || controller.activeScrollDirection == action
        let isHovered = hoveredControl == "dir_\(action)"
        return Button {
            triggerDirection(action)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .bold))
                .foregroundColor(isActive ? .white : .white.opacity(isHovered ? 0.78 : 0.48))
                .frame(width: width, height: height)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredControl = hovering ? "dir_\(action)" : (hoveredControl == "dir_\(action)" ? nil : hoveredControl)
        }
    }

    private func triggerDirection(_ action: String) {
        controller.sendCommand(action)
        flashFeedback(action)
    }

    private func flashFeedback(_ action: String) {
        feedbackTask?.cancel()
        lastFeedback = action
        feedbackTask = Task {
            try? await Task.sleep(nanoseconds: 160_000_000)
            guard !Task.isCancelled else { return }
            if lastFeedback == action { lastFeedback = nil }
        }
    }

    // MARK: - Siri Remote 2-Column Button Matrix (Full Width)

    private var siriButtonMatrix: some View {
        let buttonHeight: CGFloat = 46
        let vSpacing: CGFloat = 10
        let hSpacing: CGFloat = 12
        let rockerHeight: CGFloat = buttonHeight * 2 + vSpacing
        let cornerRadius: CGFloat = buttonHeight / 2

        return VStack(spacing: vSpacing) {
            // Row 1: Back (<) | TV / Home
            HStack(spacing: hSpacing) {
                siriPillButton(
                    symbol: "chevron.backward",
                    label: "Back (Esc / ⌫)",
                    height: buttonHeight,
                    highlighted: lastFeedback == "menu"
                ) {
                    controller.sendCommand("menu")
                    flashFeedback("menu")
                }

                HoldActionPillButton(
                    symbol: "tv",
                    height: buttonHeight,
                    highlighted: lastFeedback == "home",
                    help: "Home (Hold = Control Center)",
                    onTap: {
                        controller.sendCommand("home")
                        flashFeedback("home")
                    },
                    onHold: {
                        controller.sendCommand("home_hold")
                        flashFeedback("home")
                    }
                )
            }

            // Rows 2 & 3: [ Play/Pause over Mute ] | [ Vertical Volume Rocker (+/-) ]
            HStack(alignment: .center, spacing: hSpacing) {
                VStack(spacing: vSpacing) {
                    siriPillButton(
                        symbol: "playpause.fill",
                        label: "Play/Pause (Space)",
                        height: buttonHeight,
                        highlighted: lastFeedback == "playPause"
                    ) {
                        controller.sendCommand("play_pause")
                        flashFeedback("playPause")
                    }

                    siriPillButton(
                        symbol: "speaker.slash.fill",
                        label: "Mute (M)",
                        height: buttonHeight,
                        highlighted: lastFeedback == "mute"
                    ) {
                        controller.toggleMute()
                        flashFeedback("mute")
                    }
                }
                .frame(maxWidth: .infinity)

                // Vertical Volume Rocker (+ / -)
                VStack(spacing: 0) {
                    Button {
                        controller.sendCommand("volume_up")
                        flashFeedback("volume_up")
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 16, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .frame(height: (rockerHeight - 1) / 2)
                            .background(
                                lastFeedback == "volume_up"
                                    ? Color.white.opacity(0.24)
                                    : (hoveredControl == "volume_up" ? Color.white.opacity(0.06) : Color.clear)
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { hovering in
                        hoveredControl = hovering ? "volume_up" : (hoveredControl == "volume_up" ? nil : hoveredControl)
                    }
                    .help("Volume Up (+)")

                    Rectangle()
                        .fill(Color.white.opacity(0.14))
                        .frame(width: 44, height: 1)

                    Button {
                        controller.sendCommand("volume_down")
                        flashFeedback("volume_down")
                    } label: {
                        Image(systemName: "minus")
                            .font(.system(size: 16, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .frame(height: (rockerHeight - 1) / 2)
                            .background(
                                lastFeedback == "volume_down"
                                    ? Color.white.opacity(0.24)
                                    : (hoveredControl == "volume_down" ? Color.white.opacity(0.06) : Color.clear)
                            )
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { hovering in
                        hoveredControl = hovering ? "volume_down" : (hoveredControl == "volume_down" ? nil : hoveredControl)
                    }
                    .help("Volume Down (-)")
                }
                .frame(maxWidth: .infinity)
                .frame(height: rockerHeight)
                .background(Color.white.opacity(0.09))
                .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .stroke(Color.white.opacity(0.14), lineWidth: 0.75)
                )
            }
        }
        .padding(.vertical, 2)
    }

    private func siriPillButton(
        symbol: String,
        label: String,
        height: CGFloat,
        highlighted: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        let hoverKey = "pill_\(symbol)"
        let isHovered = hoveredControl == hoverKey
        return Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .medium))
                .frame(maxWidth: .infinity)
                .frame(height: height)
                .background(
                    highlighted
                        ? Color.white.opacity(0.24)
                        : Color.white.opacity(isHovered ? 0.14 : 0.09)
                )
                .clipShape(Capsule())
                .overlay(
                    Capsule()
                        .stroke(Color.white.opacity(isHovered ? 0.22 : 0.14), lineWidth: 0.75)
                )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredControl = hovering ? hoverKey : (hoveredControl == hoverKey ? nil : hoveredControl)
        }
        .help(label)
    }

    // MARK: - Skip 10s + Live Keyboard Utility Row

    private var remoteUtilityRow: some View {
        HStack(spacing: 10) {
            smallPillButton(symbol: "gobackward.10", help: "Skip Back 10s", highlighted: lastFeedback == "skip_backward") {
                controller.sendCommand("skip_backward")
                flashFeedback("skip_backward")
            }

            Button {
                showKeyboardBar.toggle()
                if showKeyboardBar {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                        isTextFieldFocused = true
                    }
                } else {
                    textInput = ""
                    controller.resetLiveText()
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "keyboard")
                        .font(.system(size: 13, weight: .medium))
                    Text("Keyboard")
                        .font(.system(size: 12, weight: .medium))
                    if controller.isKeyboardFocusedOnTV {
                        Circle().fill(Color.green).frame(width: 6, height: 6)
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: 38)
                .background(showKeyboardBar ? Color.blue.opacity(0.45) : Color.white.opacity(0.09))
                .clipShape(Capsule())
                .overlay(
                    Capsule()
                        .stroke(Color.white.opacity(0.14), lineWidth: 0.75)
                )
            }
            .buttonStyle(.plain)
            .help("Live Keyboard (K)")

            smallPillButton(symbol: "goforward.10", help: "Skip Forward 10s", highlighted: lastFeedback == "skip_forward") {
                controller.sendCommand("skip_forward")
                flashFeedback("skip_forward")
            }
        }
    }

    private func smallPillButton(
        symbol: String,
        help: String,
        highlighted: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        let hoverKey = "small_\(symbol)"
        let isHovered = hoveredControl == hoverKey
        return Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .medium))
                .frame(width: 66, height: 38)
                .background(
                    highlighted
                        ? Color.white.opacity(0.24)
                        : Color.white.opacity(isHovered ? 0.14 : 0.09)
                )
                .clipShape(Capsule())
                .overlay(
                    Capsule()
                        .stroke(Color.white.opacity(isHovered ? 0.22 : 0.14), lineWidth: 0.75)
                )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredControl = hovering ? hoverKey : (hoveredControl == hoverKey ? nil : hoveredControl)
        }
        .help(help)
    }

    // MARK: - Live Incremental Keyboard Bar

    private var keyboardInputBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11))
                .foregroundColor(controller.isKeyboardFocusedOnTV ? .green : .secondary)

            TextField("Live type to Apple TV...", text: $textInput)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .focused($isTextFieldFocused)
                .onChange(of: textInput) { _, newValue in
                    controller.updateLiveText(newValue)
                }
                .onSubmit {
                    textInput = ""
                    controller.resetLiveText()
                    showKeyboardBar = false
                }

            Button {
                textInput = ""
                controller.clearRemoteText()
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundColor(.secondary)
            }
            .buttonStyle(.plain)
            .help("Clear Apple TV text field")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.white.opacity(0.1))
        .clipShape(Capsule())
    }

    // MARK: - Visual App Icon Grid (with Drag-to-Reorder)

    private var appGridSection: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                TextField("Search apps...", text: $appSearch)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .focused($isTextFieldFocused)
                if !appSearch.isEmpty {
                    Button { appSearch = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.white.opacity(0.08))
            .clipShape(Capsule())

            let filtered = controller.apps.filter {
                appSearch.isEmpty || $0.name.localizedCaseInsensitiveContains(appSearch)
            }

            if filtered.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "square.grid.2x2")
                        .font(.system(size: 24))
                        .foregroundColor(.secondary)
                    Text(controller.connectedDevice == nil ? "Connect to an Apple TV first." : "No apps loaded.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    if controller.connectedDevice != nil {
                        Button("Reload Apps") {
                            Task { await controller.fetchApps() }
                        }
                        .controlSize(.small)
                    }
                }
                .frame(height: 220)
            } else {
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 4), spacing: 12) {
                        ForEach(filtered) { app in
                            AppTileView(
                                app: app,
                                iconLoader: controller.iconLoader,
                                onTap: {
                                    controller.launchApp(app)
                                    selectedTab = .remote
                                },
                                onPinToTop: {
                                    withAnimation(.easeInOut(duration: 0.15)) {
                                        controller.moveAppToTop(id: app.id)
                                    }
                                }
                            )
                            .onDrag {
                                draggingAppId = app.id
                                return NSItemProvider(object: app.id as NSString)
                            }
                            .onDrop(of: [UTType.text], delegate: AppDropDelegate(
                                targetAppId: app.id,
                                draggingAppId: $draggingAppId,
                                onMove: { fromId, toId in
                                    withAnimation(.easeInOut(duration: 0.15)) {
                                        controller.moveApp(fromId: fromId, toId: toId)
                                    }
                                }
                            ))
                        }
                    }
                    .padding(.vertical, 4)
                }
                .frame(height: 240)
            }
        }
    }

    // MARK: - Footer

    private var footerBar: some View {
        HStack(spacing: 8) {
            if let err = controller.errorMessage {
                Text(err)
                    .font(.system(size: 10))
                    .foregroundColor(.red.opacity(0.9))
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else if let status = controller.statusMessage {
                Text(status)
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Spacer()
            }

            Text("⌥⌘T")
                .font(.system(size: 10, design: .monospaced))
                .foregroundColor(.secondary.opacity(0.7))
        }
    }

    // MARK: - Device Picker Popover

    private var devicePickerPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Nearby Apple TVs")
                    .font(.headline)
                Spacer()
                Button {
                    Task { await controller.scanDevices() }
                } label: {
                    if controller.isScanning {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .buttonStyle(.plain)
                .disabled(controller.isScanning)
            }

            if controller.devices.isEmpty {
                Text(controller.isScanning ? "Scanning Wi-Fi & local network..." : "No Apple TVs discovered yet.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .padding(.vertical, 6)
            } else {
                ForEach(controller.devices) { device in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(device.name)
                                    .font(.system(size: 13, weight: .medium))
                                Text("\(device.model) • \(device.address)")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            if controller.connectedDevice?.id == device.id {
                                Button("Disconnect") {
                                    Task { await controller.disconnect() }
                                }
                                .controlSize(.small)
                            } else if device.companionPaired {
                                Button("Connect") {
                                    showDevicePicker = false
                                    Task { await controller.connect(device: device) }
                                }
                                .controlSize(.small)
                                .buttonStyle(.borderedProminent)
                            } else {
                                Button("Pair") {
                                    showDevicePicker = false
                                    Task { await controller.startPairing(device: device, target: .companion) }
                                }
                                .controlSize(.small)
                                .buttonStyle(.borderedProminent)
                            }
                        }

                        if device.companionPaired {
                            HStack(spacing: 10) {
                                if controller.connectedDevice?.id == device.id {
                                    if controller.isAirPlayConnected {
                                        Label("Now Playing Active", systemImage: "checkmark.circle.fill")
                                            .font(.caption2)
                                            .foregroundColor(.green.opacity(0.9))
                                    } else {
                                        Button("Reconnect Now Playing") {
                                            Task { await controller.reconnectAirPlay() }
                                        }
                                        .buttonStyle(.link)
                                        .font(.caption2)
                                    }
                                } else if !device.airplayPaired {
                                    Button("Pair AirPlay (Now Playing)") {
                                        showDevicePicker = false
                                        Task { await controller.startPairing(device: device, target: .airplay) }
                                    }
                                    .buttonStyle(.link)
                                    .font(.caption2)
                                }
                                Button("Unpair") {
                                    Task { await controller.unpair(device: device) }
                                }
                                .buttonStyle(.link)
                                .foregroundColor(.red)
                                .font(.caption2)
                            }
                        }
                    }
                    .padding(.vertical, 2)
                }
            }

            Divider()

            HStack(spacing: 6) {
                TextField("Manual IP (e.g. 192.168.1.50)", text: $manualIP)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)
                Button("Find") {
                    Task { await controller.scanDevices(manualHost: manualIP) }
                }
                .controlSize(.small)
                .disabled(manualIP.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(12)
        .frame(width: 300)
    }

    // MARK: - PIN Pairing Sheet

    private var pairingSheet: some View {
        VStack(spacing: 14) {
            Image(systemName: controller.pairingTarget == .companion ? "appletvremote.gen4.fill" : "airplayvideo")
                .font(.system(size: 28))
                .foregroundColor(.accentColor)

            Text(controller.pairingTarget.title)
                .font(.headline)

            Text(controller.pairingTarget.subtitle)
                .font(.caption)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)

            TextField("0000", text: $pinInput)
                .textFieldStyle(.roundedBorder)
                .multilineTextAlignment(.center)
                .font(.system(size: 20, weight: .bold, design: .monospaced))
                .frame(width: 120)
                .onSubmit { submitPin() }

            if let err = controller.errorMessage {
                Text(err)
                    .font(.caption2)
                    .foregroundColor(.red)
                    .multilineTextAlignment(.center)
            }

            HStack(spacing: 10) {
                Button(controller.pairingTarget == .airplay ? "Skip" : "Cancel") {
                    pinInput = ""
                    controller.skipOrCancelPairing()
                }
                Button(controller.isSubmittingPin ? "Pairing..." : "Pair") {
                    submitPin()
                }
                .buttonStyle(.borderedProminent)
                .disabled(controller.isSubmittingPin || pinInput.trimmingCharacters(in: .whitespaces).count < 4)
            }
        }
        .padding(20)
        .frame(width: 280)
    }

    private func submitPin() {
        let code = pinInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard code.count >= 4 else { return }
        pinInput = ""
        Task { await controller.finishPairing(pin: code) }
    }
}

// MARK: - Circular Clickpad Trackpad Scroll Monitor

private struct ClickpadScrollMonitor: NSViewRepresentable {
    let isEnabled: Bool
    let onScroll: (NSEvent) -> Bool
    let onTeardown: () -> Void

    func makeNSView(context: Context) -> ClickpadScrollNSView {
        let view = ClickpadScrollNSView()
        view.isScrollEnabled = isEnabled
        view.onScroll = onScroll
        view.onTeardown = onTeardown
        return view
    }

    func updateNSView(_ nsView: ClickpadScrollNSView, context: Context) {
        nsView.isScrollEnabled = isEnabled
        nsView.onScroll = onScroll
        nsView.onTeardown = onTeardown
    }

    static func dismantleNSView(_ nsView: ClickpadScrollNSView, coordinator: ()) {
        nsView.tearDown()
    }
}

private final class ClickpadScrollNSView: NSView {
    var isScrollEnabled = true
    var onScroll: ((NSEvent) -> Bool)?
    var onTeardown: (() -> Void)?
    private var monitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            installMonitorIfNeeded()
        } else {
            tearDown()
        }
    }

    private func installMonitorIfNeeded() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            let consumed = MainActor.assumeIsolated {
                guard let self,
                      self.isScrollEnabled,
                      let win = self.window,
                      win.isVisible,
                      event.window === win else {
                    return false
                }
                let pt = self.convert(event.locationInWindow, from: nil)
                let radius = min(self.bounds.width, self.bounds.height) / 2
                let dx = pt.x - self.bounds.midX
                let dy = pt.y - self.bounds.midY
                guard radius > 0, (dx * dx + dy * dy) <= (radius * radius) else {
                    return false
                }
                return self.onScroll?(event) ?? false
            }
            return consumed ? nil : event
        }
    }

    func tearDown() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        Task { @MainActor [onTeardown] in
            onTeardown?()
        }
    }

    deinit {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
    }
}

// MARK: - Window Anchor for Scoped Keyboard Routing

private struct RemoteWindowAnchor: NSViewRepresentable {
    let controller: RemoteController
    let isRemoteTab: Bool
    let isTextFieldFocused: Bool
    let isDevicePickerOpen: Bool
    let onFeedback: (String) -> Void
    let onToggleKeyboardBar: () -> Void
    let onUnfocusTextField: () -> Void

    func makeNSView(context: Context) -> WindowObserverNSView {
        let view = WindowObserverNSView()
        view.onWindowChange = { [self] window in
            sync(window: window)
        }
        return view
    }

    func updateNSView(_ nsView: WindowObserverNSView, context: Context) {
        nsView.onWindowChange = { [self] window in
            sync(window: window)
        }
        if let window = nsView.window {
            sync(window: window)
        }
    }

    static func dismantleNSView(_ nsView: WindowObserverNSView, coordinator: ()) {
        if let window = nsView.lastWindow {
            Task { @MainActor in
                RemoteKeyboardRouter.shared.unregister(window: window)
            }
        }
    }

    private func sync(window: NSWindow) {
        let state = RemoteKeyboardRouter.WindowState(
            window: window,
            controller: controller,
            isRemoteTab: isRemoteTab,
            isTextFieldFocused: isTextFieldFocused,
            isDevicePickerOpen: isDevicePickerOpen,
            onFeedback: onFeedback,
            onToggleKeyboardBar: onToggleKeyboardBar,
            onUnfocusTextField: onUnfocusTextField
        )
        Task { @MainActor in
            RemoteKeyboardRouter.shared.register(window: window, state: state)
        }
    }
}

private final class WindowObserverNSView: NSView {
    weak var lastWindow: NSWindow?
    var onWindowChange: ((NSWindow) -> Void)?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let prev = lastWindow, prev !== window {
            Task { @MainActor in
                RemoteKeyboardRouter.shared.unregister(window: prev)
            }
        }
        lastWindow = window
        if let window {
            onWindowChange?(window)
        }
    }
}

// MARK: - Tap/Hold Pill Button (e.g. TV/Home + Hold for Control Center)

private struct HoldActionPillButton: View {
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

private struct PowerButton: View {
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

// MARK: - Now Playing Artwork + App Icon Badge

private struct NowPlayingArtworkView: View {
    let np: NowPlayingInfo
    @ObservedObject var iconLoader: AppIconLoader

    var body: some View {
        let mediaArtwork: NSImage? = {
            guard let b64 = np.artworkBase64,
                  let data = Data(base64Encoded: b64) else { return nil }
            return NSImage(data: data)
        }()
        let appIcon: NSImage? = np.appId.flatMap { iconLoader.icons[$0] }

        ZStack(alignment: .bottomTrailing) {
            if let mediaArtwork {
                Image(nsImage: mediaArtwork)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 42, height: 42)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                if let appIcon {
                    Image(nsImage: appIcon)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 16, height: 16)
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .stroke(Color(red: 0.09, green: 0.09, blue: 0.11), lineWidth: 1.5)
                        )
                        .offset(x: 3, y: 3)
                }
            } else if let appIcon {
                let isWide = appIcon.size.width > appIcon.size.height * 1.15
                if isWide {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(Color.white.opacity(0.08))
                        .frame(width: 42, height: 42)
                        .overlay(
                            Image(nsImage: appIcon)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .padding(3)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                } else {
                    Image(nsImage: appIcon)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 42, height: 42)
                        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                }
            } else {
                let symbol = np.appId.flatMap { AppIconLoader.builtInSymbols[$0] } ?? "tv"
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(Color.white.opacity(0.08))
                    .frame(width: 42, height: 42)
                    .overlay(
                        Image(systemName: symbol)
                            .foregroundColor(.secondary)
                    )
            }
        }
        .frame(width: 42, height: 42)
        .task(id: np.appId) {
            if let appId = np.appId, !appId.isEmpty {
                iconLoader.loadIcons(for: [TVApp(id: appId, name: np.appName ?? appId)])
            }
        }
    }
}

// MARK: - App Grid Tile + Drag Reorder Delegate

private struct AppTileView: View {
    let app: TVApp
    @ObservedObject var iconLoader: AppIconLoader
    let onTap: () -> Void
    var onPinToTop: (() -> Void)? = nil

    @State private var isHovered = false

    var body: some View {
        Button(action: onTap) {
            VStack(spacing: 4) {
                ZStack {
                    if let img = iconLoader.icons[app.id] {
                        let isWideBanner = img.size.width > img.size.height * 1.15
                        if isWideBanner {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(Color.white.opacity(0.08))
                                .frame(width: 46, height: 46)
                                .overlay(
                                    Image(nsImage: img)
                                        .resizable()
                                        .aspectRatio(contentMode: .fit)
                                        .padding(3)
                                )
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        } else {
                            Image(nsImage: img)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .frame(width: 46, height: 46)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                    } else if let symbol = AppIconLoader.builtInSymbols[app.id] {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.white.opacity(0.12))
                            .frame(width: 46, height: 46)
                            .overlay(
                                Image(systemName: symbol)
                                    .font(.system(size: 18))
                                    .foregroundColor(.white.opacity(0.9))
                            )
                    } else {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.white.opacity(0.10))
                            .frame(width: 46, height: 46)
                            .overlay(
                                Text(String(app.name.prefix(2)).uppercased())
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundColor(.white.opacity(0.75))
                            )
                    }
                }
                .scaleEffect(isHovered ? 1.06 : 1.0)
                .animation(.easeOut(duration: 0.12), value: isHovered)
                .shadow(color: .black.opacity(0.35), radius: isHovered ? 4 : 2, y: 1)

                Text(app.name)
                    .font(.system(size: 9))
                    .foregroundColor(.white.opacity(isHovered ? 1.0 : 0.85))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .frame(width: 56)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .contextMenu {
            Button("Launch \(app.name)") { onTap() }
            if let onPinToTop {
                Button("Move to Top") { onPinToTop() }
            }
        }
        .help("Launch \(app.name) (drag to reorder)")
    }
}

private struct KeyboardShortcutsSheet: View {
    @Environment(\.dismiss) private var dismiss

    private let rows: [(key: String, action: String)] = [
        ("↑ ↓ ← →", "Navigate (hold to scroll)"),
        ("Return", "Select"),
        ("Esc / ⌫", "Back (hold for Home)"),
        ("H", "TV / Home (hold = Control Center)"),
        ("Space", "Play / Pause"),
        ("[  /  ]", "Skip Back / Forward 10s"),
        ("+  /  −", "Volume Up / Down"),
        ("M", "Mute (HDMI-CEC)"),
        ("K", "Toggle Live Keyboard"),
        ("⌥⌘T", "Toggle Floating Remote (Global)"),
        ("2-Finger Scroll", "Touchpad swipe over clickpad"),
        ("Mac Media Keys", "Volume, Mute, Play, Skip (focused)"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("Keyboard & Trackpad Shortcuts", systemImage: "keyboard")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Button("Done") { dismiss() }
                    .controlSize(.small)
            }

            Divider()

            VStack(spacing: 6) {
                ForEach(rows, id: \.key) { row in
                    HStack {
                        Text(row.action)
                            .font(.system(size: 11))
                            .foregroundColor(.white.opacity(0.85))
                        Spacer()
                        Text(row.key)
                            .font(.system(size: 10, weight: .medium, design: .monospaced))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.white.opacity(0.10))
                            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    }
                }
            }
        }
        .padding(16)
        .frame(width: 310)
        .background(Color(red: 0.11, green: 0.11, blue: 0.13))
        .foregroundColor(.white)
        .environment(\.colorScheme, .dark)
    }
}

private struct AppDropDelegate: DropDelegate {
    let targetAppId: String
    @Binding var draggingAppId: String?
    let onMove: (String, String) -> Void

    func dropEntered(info: DropInfo) {
        guard let from = draggingAppId, from != targetAppId else { return }
        onMove(from, targetAppId)
    }

    func performDrop(info: DropInfo) -> Bool {
        draggingAppId = nil
        return true
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }
}
