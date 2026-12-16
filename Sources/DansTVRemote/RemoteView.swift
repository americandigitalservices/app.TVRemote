import SwiftUI
#if os(macOS)
import AppKit
#endif
import UniformTypeIdentifiers

enum RemoteTab: String, CaseIterable {
    case remote = "Remote"
    case tvControls = "TV"
    case apps = "Apps"
}

#if os(iOS)
private enum IPadSecondaryPane: String, CaseIterable {
    case tvControls = "TV Controls"
    case apps = "Apps"
}
#endif

#if os(macOS)
private struct MainColumnHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 580
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        let next = nextValue()
        if next > 0 { value = next }
    }
}
#endif

struct RemoteView: View {
    @ObservedObject var controller: RemoteController
    var isFloatingWindow: Bool = false
    var onToggleFloating: (() -> Void)? = nil

    @State private var selectedTab: RemoteTab = .remote
    @State private var showDevicePicker = false
    @State private var showKeyboardBar = false
    @State private var showShortcutsSheet = false
    @State private var showTVExtrasPanel = false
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
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var ipadSecondaryPane: IPadSecondaryPane = .tvControls
    @State private var clickpadPressZone: String? = nil
    @State private var clickpadDidRepeat = false
    @State private var clickpadHoldTask: Task<Void, Never>? = nil
    #endif
    #if os(macOS)
    @State private var hostScreenHeight: CGFloat = NSScreen.main?.frame.height ?? 900
    @State private var mainColumnHeight: CGFloat = 580
    #endif
    @FocusState private var isTextFieldFocused: Bool

    private var hasExtendedControls: Bool {
        controller.currentCapabilities.contains(.extendedControls)
    }

    private var availableTabs: [RemoteTab] {
        #if os(macOS)
        return [.remote, .apps]
        #else
        return hasExtendedControls ? [.remote, .tvControls, .apps] : [.remote, .apps]
        #endif
    }

    #if os(macOS)
    private var isMacExtrasOpen: Bool {
        selectedTab == .remote && showTVExtrasPanel && hasExtendedControls
    }
    #endif

    var body: some View {
        #if os(macOS)
        HStack(alignment: .top, spacing: 0) {
            mainContent
                .padding(14)
                .frame(width: 292)
                .background(
                    GeometryReader { geo in
                        Color.clear.preference(key: MainColumnHeightKey.self, value: geo.size.height)
                    }
                )

            if isMacExtrasOpen {
                Rectangle()
                    .fill(Color.white.opacity(0.08))
                    .frame(width: 1)

                TVExtrasControlsView(
                    controller: controller,
                    compact: true,
                    showHeader: true,
                    onClose: {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            showTVExtrasPanel = false
                        }
                    }
                )
                .frame(width: 286, height: max(460, mainColumnHeight))
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .onPreferenceChange(MainColumnHeightKey.self) { height in
            if abs(mainColumnHeight - height) > 1 {
                mainColumnHeight = height
            }
        }
        .animation(.easeInOut(duration: 0.18), value: isMacExtrasOpen)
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
                },
                onScreenHeightChange: { height in
                    if abs(hostScreenHeight - height) > 1 {
                        hostScreenHeight = height
                    }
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
        .onChange(of: controller.connectedDevice?.id) { _, _ in
            if !hasExtendedControls {
                showTVExtrasPanel = false
            }
        }
        .sheet(isPresented: $controller.isPairingInProgress) {
            pairingSheet
        }
        .sheet(isPresented: $showShortcutsSheet) {
            KeyboardShortcutsSheet()
        }
        #else
        ZStack {
            Color(red: 0.09, green: 0.09, blue: 0.11)
                .ignoresSafeArea()

            if horizontalSizeClass == .regular {
                ipadDashboard
            } else {
                mainContent
                    .padding(.horizontal, 18)
                    .padding(.top, 8)
                    .padding(.bottom, 12)
                    .frame(maxWidth: 440, maxHeight: .infinity)
            }
        }
        .foregroundColor(.white)
        .environment(\.colorScheme, .dark)
        .preferredColorScheme(.dark)
        .onChange(of: controller.isKeyboardFocusedOnTV) { _, focused in
            if focused && !showKeyboardBar {
                showKeyboardBar = true
            }
        }
        .onChange(of: controller.connectedDevice?.id) { _, _ in
            if !hasExtendedControls && selectedTab == .tvControls {
                selectedTab = .remote
            }
            if !hasExtendedControls && ipadSecondaryPane == .tvControls {
                ipadSecondaryPane = .apps
            }
            if horizontalSizeClass == .regular && controller.connectedDevice != nil && controller.apps.isEmpty {
                Task { await controller.fetchApps() }
            }
        }
        .sheet(isPresented: $showDevicePicker) {
            NavigationStack {
                ScrollView {
                    devicePickerPopover
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                }
                .background(Color(red: 0.09, green: 0.09, blue: 0.11).ignoresSafeArea())
                .navigationTitle("Nearby TVs")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button {
                            Task { await controller.scanDevices() }
                        } label: {
                            if controller.isScanning {
                                ProgressView()
                            } else {
                                Image(systemName: "arrow.clockwise")
                            }
                        }
                        .disabled(controller.isScanning)
                    }
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Done") { showDevicePicker = false }
                    }
                }
            }
            .preferredColorScheme(.dark)
            .task {
                if controller.devices.isEmpty && !controller.isScanning {
                    await controller.scanDevices()
                }
            }
        }
        .sheet(isPresented: $controller.isPairingInProgress) {
            pairingSheet
                .presentationDetents([.medium])
                .preferredColorScheme(.dark)
        }
        #endif
    }

    private var mainContent: some View {
        VStack(spacing: 10) {
            headerBar
            tabPicker

            if selectedTab == .remote {
                nowPlayingPanel
                #if os(iOS)
                Spacer(minLength: 4)
                #endif
                siriClickpadArea
                #if os(iOS)
                Spacer(minLength: 4)
                #endif
                siriButtonMatrix
                if showKeyboardBar {
                    keyboardInputBar
                }
                remoteUtilityRow(showExtrasButton: true)
            } else if selectedTab == .tvControls {
                #if os(iOS)
                VStack(spacing: 10) {
                    CompactNavVolumeStrip(controller: controller)
                    TVExtrasControlsView(controller: controller, compact: false, showHeader: false)
                        .frame(maxHeight: .infinity)
                }
                .contentShape(Rectangle())
                .simultaneousGesture(tabSwipeGesture)
                #endif
            } else {
                appGridSection(columnsCount: 4, switchToRemoteOnLaunch: true)
                    #if os(iOS)
                    .simultaneousGesture(tabSwipeGesture)
                    #endif
            }

            footerBar
        }
    }

    #if os(iOS)
    /// Horizontal swipe between Remote / TV / Apps tabs (attached to tab bar, TV tab, and Apps tab so clickpad swipes stay conflict-free).
    private var tabSwipeGesture: some Gesture {
        DragGesture(minimumDistance: 28, coordinateSpace: .local)
            .onEnded { value in
                let dx = value.translation.width
                let dy = value.translation.height
                guard abs(dx) > 48, abs(dx) > abs(dy) * 1.6 else { return }
                let tabs = availableTabs
                guard let currentIdx = tabs.firstIndex(of: selectedTab) else { return }
                let targetIdx = dx < 0 ? currentIdx + 1 : currentIdx - 1
                guard tabs.indices.contains(targetIdx) else { return }
                let nextTab = tabs[targetIdx]
                withAnimation(.easeInOut(duration: 0.18)) {
                    selectedTab = nextTab
                }
                PlatformHaptics.selection()
                if nextTab == .apps && controller.apps.isEmpty {
                    Task { await controller.fetchApps() }
                }
            }
    }

    // MARK: - iPad Adaptive 3-Column Landscape / 2-Column Portrait Dashboard

    private var ipadDashboard: some View {
        GeometryReader { geo in
            let isLandscape = geo.size.width >= 900
            let showThreeColumns = isLandscape && hasExtendedControls

            VStack(spacing: 14) {
                headerBar
                    .padding(.horizontal, 4)

                HStack(alignment: .top, spacing: 16) {
                    // Column 1: Main Remote (always visible)
                    VStack(spacing: 12) {
                        nowPlayingPanel
                        Spacer(minLength: 4)
                        siriClickpadArea
                        Spacer(minLength: 4)
                        siriButtonMatrix
                        if showKeyboardBar {
                            keyboardInputBar
                        }
                        remoteUtilityRow(showExtrasButton: false)
                    }
                    .padding(16)
                    .frame(width: showThreeColumns ? min(360, max(310, geo.size.width * 0.31)) : min(380, max(320, geo.size.width * 0.45)))
                    .frame(maxHeight: .infinity)
                    .background(Color.white.opacity(0.035))
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(Color.white.opacity(0.08), lineWidth: 0.75)
                    )

                    if showThreeColumns {
                        // Column 2 (Landscape): Extended TV Controls
                        TVExtrasControlsView(controller: controller, compact: false, showHeader: true)
                            .padding(.horizontal, 12)
                            .padding(.bottom, 10)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                            .background(Color.white.opacity(0.035))
                            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    .stroke(Color.white.opacity(0.08), lineWidth: 0.75)
                            )

                        // Column 3 (Landscape): Apps Grid
                        ipadAppsColumn
                    } else {
                        // Portrait (2 columns) OR Apple TV Landscape (2 columns)
                        VStack(spacing: 10) {
                            if hasExtendedControls {
                                HStack(spacing: 4) {
                                    ForEach(IPadSecondaryPane.allCases, id: \.self) { pane in
                                        let isSelected = ipadSecondaryPane == pane
                                        Button {
                                            withAnimation(.easeInOut(duration: 0.16)) {
                                                ipadSecondaryPane = pane
                                            }
                                            if pane == .apps && controller.apps.isEmpty {
                                                Task { await controller.fetchApps() }
                                            }
                                        } label: {
                                            Text(pane.rawValue)
                                                .font(.system(size: 12, weight: .semibold))
                                                .frame(maxWidth: .infinity)
                                                .padding(.vertical, 6)
                                                .background(isSelected ? Color.white.opacity(0.16) : Color.clear)
                                                .clipShape(Capsule())
                                                .contentShape(Capsule())
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                                .padding(3)
                                .background(Color.white.opacity(0.06))
                                .clipShape(Capsule())
                                .padding(.horizontal, 14)
                                .padding(.top, 14)

                                if ipadSecondaryPane == .tvControls {
                                    TVExtrasControlsView(controller: controller, compact: false, showHeader: false)
                                        .padding(.horizontal, 12)
                                        .padding(.bottom, 10)
                                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                                } else {
                                    appGridSection(columnsCount: 4, switchToRemoteOnLaunch: false)
                                        .padding(.horizontal, 14)
                                        .padding(.bottom, 14)
                                }
                            } else {
                                ipadAppsHeader
                                appGridSection(columnsCount: isLandscape ? 5 : 4, switchToRemoteOnLaunch: false)
                                    .padding(.horizontal, 14)
                                    .padding(.bottom, 14)
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Color.white.opacity(0.035))
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 18, style: .continuous)
                                .stroke(Color.white.opacity(0.08), lineWidth: 0.75)
                        )
                    }
                }
                .frame(maxHeight: .infinity)

                footerBar
                    .padding(.horizontal, 4)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
        .task {
            if controller.connectedDevice != nil && controller.apps.isEmpty {
                await controller.fetchApps()
            }
        }
    }

    private var ipadAppsHeader: some View {
        HStack {
            Label("Apps", systemImage: "square.grid.2x2")
                .font(.system(size: 13, weight: .semibold))
            Spacer()
            if controller.connectedDevice != nil {
                Button {
                    Task { await controller.fetchApps() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 14)
    }

    private var ipadAppsColumn: some View {
        VStack(spacing: 10) {
            ipadAppsHeader
            Divider().background(Color.white.opacity(0.08))
            appGridSection(columnsCount: 4, switchToRemoteOnLaunch: false)
                .padding(.horizontal, 14)
                .padding(.bottom, 14)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.white.opacity(0.035))
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(Color.white.opacity(0.08), lineWidth: 0.75)
        )
    }
    #endif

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
                    if let dev = controller.connectedDevice {
                        Image(systemName: dev.platform.symbolName)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(platformTint(dev.platform))
                    }
                    Text(controller.connectedDevice?.name ?? "Select TV")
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
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            #if os(macOS)
            .popover(isPresented: $showDevicePicker, arrowEdge: .bottom) {
                devicePickerPopover
            }
            #endif

            Spacer(minLength: 4)

            HStack(spacing: 6) {
                PowerButton(
                    isConnected: controller.connectedDevice != nil,
                    onWake: { controller.sendCommand("turn_on") },
                    onSleep: { controller.sendCommand("turn_off") }
                )

                #if os(macOS)
                if let onToggleFloating {
                    Button {
                        onToggleFloating()
                    } label: {
                        Image(systemName: isFloatingWindow ? "menubar.arrow.up.rectangle" : "pip.enter")
                            .font(.system(size: 13))
                            .frame(width: 28, height: 28)
                            .background(Color.white.opacity(0.08))
                            .clipShape(Circle())
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .platformHelp(isFloatingWindow ? "Close Floating Remote" : "Pop Out Floating Remote (⌥⌘T)")
                }
                #endif

                settingsMenu
            }
        }
    }

    private var settingsMenu: some View {
        #if os(macOS)
        let circleSize: CGFloat = 28
        #else
        let circleSize: CGFloat = 34
        #endif

        return Menu {
            Button("Wake TV") { controller.sendCommand("turn_on") }
            Button("Sleep / Power Off TV") { controller.sendCommand("turn_off") }
            if controller.currentCapabilities.contains(.inputSource) {
                Button("Switch Input / Source") { controller.sendCommand("input_source") }
            }
            #if os(macOS)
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
            #endif
            if let dev = controller.connectedDevice, dev.platform != .roku {
                Divider()
                Button("Unpair \(dev.name)", role: .destructive) {
                    Task { await controller.unpair(device: dev) }
                }
            }
            #if os(macOS)
            Divider()
            Button("Quit Dan's TV Remote") {
                controller.shutdown()
                NSApplication.shared.terminate(nil)
            }
            #endif
        } label: {
            ZStack(alignment: .topTrailing) {
                Image(systemName: "ellipsis")
                    .font(.system(size: circleSize > 30 ? 14 : 12, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: circleSize, height: circleSize)
                    .background(Color.white.opacity(0.08))
                    .clipShape(Circle())
                #if os(macOS)
                if controller.hardwareMediaKeysEnabled && !controller.isAccessibilityGranted {
                    Circle()
                        .fill(Color.orange)
                        .frame(width: 7, height: 7)
                        .offset(x: -1, y: 1)
                }
                #endif
            }
        }
        #if os(macOS)
        .menuStyle(.borderlessButton)
        #endif
        .frame(width: circleSize, height: circleSize)
        .platformHelp("Power & Settings")
    }

    // MARK: - Remote / Apps Tab Picker

    private var tabPicker: some View {
        HStack(spacing: 4) {
            ForEach(availableTabs, id: \.self) { tab in
                let hoverKey = "tab_\(tab.rawValue)"
                let isSelected = selectedTab == tab
                let isHovered = hoveredControl == hoverKey
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        selectedTab = tab
                    }
                    if tab == .apps && controller.apps.isEmpty {
                        Task { await controller.fetchApps() }
                    }
                } label: {
                    Text(tab.rawValue)
                        .font(.system(size: 11, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .background(
                            isSelected
                                ? Color.white.opacity(0.16)
                                : (isHovered ? Color.white.opacity(0.07) : Color.clear)
                        )
                        .clipShape(Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    hoveredControl = hovering ? hoverKey : (hoveredControl == hoverKey ? nil : hoveredControl)
                }
            }
        }
        .padding(3)
        .background(Color.white.opacity(0.06))
        .clipShape(Capsule())
        #if os(iOS)
        .simultaneousGesture(tabSwipeGesture)
        #endif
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
                        Text("Select a TV above")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }

                    Spacer()

                    statusBadge(text: "Offline", dotColor: .orange.opacity(0.85), muted: true)
                }
            } else if let dev = controller.connectedDevice, !dev.capabilities.contains(.nowPlaying) {
                // Clean TV status card for platforms without local Now Playing telemetry (Samsung Tizen, Fire TV Native)
                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .fill(platformTint(dev.platform).opacity(0.16))
                        .frame(width: 42, height: 42)
                        .overlay(
                            Image(systemName: dev.platform.symbolName)
                                .font(.system(size: 18))
                                .foregroundColor(platformTint(dev.platform))
                        )

                    VStack(alignment: .leading, spacing: 2) {
                        Text(dev.name)
                            .font(.system(size: 12, weight: .semibold))
                            .lineLimit(1)
                        Text("\(dev.model) • \(dev.os)")
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }

                    Spacer()

                    if (dev.platform == .fireTV || dev.platform == .androidTV) && dev.adbAvailable && !dev.fireTVUseADB {
                        Button("ADB") {
                            Task { await controller.toggleFireTVADBMode(for: dev) }
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(Color.orange.opacity(0.22))
                        .clipShape(Capsule())
                        .platformHelp("Switch to ADB mode for Now Playing & full installed app list")
                    } else {
                        statusBadge(text: dev.platform.shortBadge, dotColor: .green, muted: false)
                    }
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
                    .platformHelp("Click to Play/Pause")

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
                        if controller.currentCapabilities.contains(.scrubbing) {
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
                        } else {
                            ProgressView(value: displayedPos, total: Double(total))
                                .progressViewStyle(.linear)
                                .tint(.white.opacity(0.75))
                        }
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
                        Text(appName ?? (controller.connectedDevice?.platform == .appleTV
                            ? (controller.isAirPlayConnected ? "Apple TV is idle" : "Remote ready")
                            : "\(controller.connectedDevice?.platform.displayName ?? "TV") is idle"))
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
        #if os(macOS)
        let diameter: CGFloat = 220
        let centerDiameter: CGFloat = 94
        #else
        let diameter: CGFloat = 246
        let centerDiameter: CGFloat = 104
        #endif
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
                #if os(macOS)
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
                #endif

            // Directional click ring + recessed center Select button
            #if os(macOS)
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
                    .platformHelp("Select (Return)")
                    ringDirectionButton(symbol: "chevron.right", action: "right", width: armDepth, height: 88)
                }
                ringDirectionButton(symbol: "chevron.down", action: "down", width: 88, height: armDepth)
            }
            #else
            VStack(spacing: 0) {
                ringDirectionIndicator(symbol: "chevron.up", action: "up", width: 88, height: armDepth)
                HStack(spacing: 0) {
                    ringDirectionIndicator(symbol: "chevron.left", action: "left", width: armDepth, height: 88)
                    Circle()
                        .fill(
                            (lastFeedback == "select" || clickpadPressZone == "select")
                                ? Color.white.opacity(0.28)
                                : (isDraggingTouchpad ? Color.white.opacity(0.16) : Color(red: 0.12, green: 0.12, blue: 0.15))
                        )
                        .frame(width: centerDiameter, height: centerDiameter)
                        .overlay(
                            Circle()
                                .stroke(
                                    LinearGradient(
                                        colors: [Color.white.opacity(isDraggingTouchpad ? 0.34 : 0.18), Color.white.opacity(0.06)],
                                        startPoint: .top,
                                        endPoint: .bottom
                                    ),
                                    lineWidth: 1
                                )
                        )
                    ringDirectionIndicator(symbol: "chevron.right", action: "right", width: armDepth, height: 88)
                }
                ringDirectionIndicator(symbol: "chevron.down", action: "down", width: 88, height: armDepth)
            }
            .allowsHitTesting(false)
            #endif
        }
        #if os(macOS)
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
        #else
        .contentShape(Circle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let dist = hypot(value.translation.width, value.translation.height)
                    if !isDraggingTouchpad && clickpadPressZone == nil {
                        let zone = clickpadZone(for: value.startLocation, diameter: diameter, centerDiameter: centerDiameter)
                        clickpadPressZone = zone
                        clickpadDidRepeat = false
                        if zone != "select" {
                            clickpadHoldTask?.cancel()
                            clickpadHoldTask = Task {
                                try? await Task.sleep(nanoseconds: 420_000_000)
                                guard !Task.isCancelled else { return }
                                await MainActor.run {
                                    clickpadDidRepeat = true
                                    triggerDirection(zone)
                                }
                                while !Task.isCancelled {
                                    try? await Task.sleep(nanoseconds: 160_000_000)
                                    guard !Task.isCancelled else { return }
                                    await MainActor.run {
                                        triggerDirection(zone)
                                    }
                                }
                            }
                        }
                    }

                    if dist >= 12 {
                        clickpadHoldTask?.cancel()
                        clickpadHoldTask = nil
                        clickpadPressZone = nil
                        if !isDraggingTouchpad {
                            isDraggingTouchpad = true
                            PlatformHaptics.selection()
                            controller.touchBegan()
                        }
                        let tr = CGPoint(x: value.translation.width, y: value.translation.height)
                        controller.touchMoved(translation: tr, surfaceSize: CGSize(width: diameter, height: diameter))
                    }
                }
                .onEnded { value in
                    clickpadHoldTask?.cancel()
                    clickpadHoldTask = nil
                    if isDraggingTouchpad {
                        isDraggingTouchpad = false
                        let tr = CGPoint(x: value.translation.width, y: value.translation.height)
                        let vel = CGPoint(x: value.velocity.width, y: value.velocity.height)
                        controller.touchEnded(translation: tr, velocity: vel, surfaceSize: CGSize(width: diameter, height: diameter))
                    } else if let zone = clickpadPressZone, !clickpadDidRepeat {
                        let center = diameter / 2
                        let endDist = hypot(value.location.x - center, value.location.y - center)
                        if endDist <= (diameter / 2) + 14 {
                            triggerDirection(zone)
                        }
                    }
                    clickpadPressZone = nil
                    clickpadDidRepeat = false
                }
        )
        .onDisappear {
            clickpadHoldTask?.cancel()
            clickpadHoldTask = nil
        }
        #endif
        .frame(width: diameter, height: diameter)
        .onHover { hovering in
            isHoveringClickpad = hovering
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 2)
    }

    #if os(iOS)
    private func clickpadZone(for point: CGPoint, diameter: CGFloat, centerDiameter: CGFloat) -> String {
        let center = diameter / 2
        let dx = point.x - center
        let dy = point.y - center
        let dist = hypot(dx, dy)
        if dist <= centerDiameter / 2 {
            return "select"
        }
        if abs(dx) >= abs(dy) {
            return dx < 0 ? "left" : "right"
        } else {
            return dy < 0 ? "up" : "down"
        }
    }

    private func ringDirectionIndicator(symbol: String, action: String, width: CGFloat, height: CGFloat) -> some View {
        let isActive = lastFeedback == action || controller.activeScrollDirection == action || clickpadPressZone == action
        return Image(systemName: symbol)
            .font(.system(size: 16, weight: .bold))
            .foregroundColor(isActive ? .white : .white.opacity(0.48))
            .frame(width: width, height: height)
    }
    #endif

    #if os(macOS)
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
    #endif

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
        #if os(macOS)
        let buttonHeight: CGFloat = 46
        #else
        let buttonHeight: CGFloat = 52
        #endif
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
                    .platformHelp("Volume Up (+)")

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
                    .platformHelp("Volume Down (-)")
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
        .platformHelp(label)
    }

    // MARK: - Skip 10s + Live Keyboard Utility Row

    private func remoteUtilityRow(showExtrasButton: Bool) -> some View {
        let hasExtras = showExtrasButton && hasExtendedControls
        #if os(macOS)
        let utilityHeight: CGFloat = 38
        #else
        let utilityHeight: CGFloat = 44
        #endif
        return HStack(spacing: hasExtras ? 7 : 10) {
            smallPillButton(
                symbol: "gobackward.10",
                help: "Skip Back / Rewind",
                width: hasExtras ? 48 : 66,
                height: utilityHeight,
                highlighted: lastFeedback == "skip_backward"
            ) {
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
                HStack(spacing: 5) {
                    Image(systemName: "keyboard")
                        .font(.system(size: 13, weight: .medium))
                    Text(hasExtras ? "Type" : "Keyboard")
                        .font(.system(size: hasExtras ? 11 : 12, weight: .medium))
                    if controller.isKeyboardFocusedOnTV {
                        Circle().fill(Color.green).frame(width: 6, height: 6)
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: utilityHeight)
                .background(showKeyboardBar ? Color.blue.opacity(0.45) : Color.white.opacity(0.09))
                .clipShape(Capsule())
                .overlay(
                    Capsule()
                        .stroke(Color.white.opacity(0.14), lineWidth: 0.75)
                )
            }
            .buttonStyle(.plain)
            .platformHelp("Live Keyboard (K)")

            if hasExtras {
                #if os(macOS)
                let isExtrasActive = isMacExtrasOpen
                #else
                let isExtrasActive = selectedTab == .tvControls
                #endif
                Button {
                    #if os(macOS)
                    withAnimation(.easeInOut(duration: 0.18)) {
                        showTVExtrasPanel.toggle()
                    }
                    #else
                    withAnimation(.easeInOut(duration: 0.18)) {
                        selectedTab = .tvControls
                    }
                    PlatformHaptics.selection()
                    #endif
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "square.grid.3x3")
                            .font(.system(size: 12, weight: .medium))
                        Text("TV")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .frame(height: utilityHeight)
                    .background(isExtrasActive ? Color.blue.opacity(0.45) : Color.white.opacity(0.09))
                    .clipShape(Capsule())
                    .overlay(
                        Capsule()
                            .stroke(Color.white.opacity(isExtrasActive ? 0.30 : 0.14), lineWidth: 0.75)
                    )
                }
                .buttonStyle(.plain)
                .platformHelp("Toggle Extended TV Controls Side Panel")
            }

            smallPillButton(
                symbol: "goforward.10",
                help: "Skip Forward / Fast Forward",
                width: hasExtras ? 48 : 66,
                height: utilityHeight,
                highlighted: lastFeedback == "skip_forward"
            ) {
                controller.sendCommand("skip_forward")
                flashFeedback("skip_forward")
            }
        }
    }

    private func smallPillButton(
        symbol: String,
        help: String,
        width: CGFloat = 66,
        height: CGFloat = 38,
        highlighted: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        let hoverKey = "small_\(symbol)"
        let isHovered = hoveredControl == hoverKey
        return Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .medium))
                .frame(width: width, height: height)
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
        .platformHelp(help)
    }

    // MARK: - Live Incremental Keyboard Bar

    private var keyboardInputBar: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 11))
                .foregroundColor(controller.isKeyboardFocusedOnTV ? .green : .secondary)

            TextField("Live type to TV...", text: $textInput)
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
            .platformHelp("Clear TV text field")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color.white.opacity(0.1))
        .clipShape(Capsule())
    }

    // MARK: - Visual App Icon Grid (with Drag-to-Reorder)

    private func appGridSection(columnsCount: Int = 4, switchToRemoteOnLaunch: Bool = true) -> some View {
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
                    Text(controller.connectedDevice == nil ? "Connect to a TV first." : "No apps loaded.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    if controller.connectedDevice != nil {
                        Button("Reload Apps") {
                            Task { await controller.fetchApps() }
                        }
                        .controlSize(.small)
                    }
                }
                #if os(macOS)
                .frame(height: 220)
                #else
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                #endif
            } else {
                ScrollView {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: columnsCount), spacing: 12) {
                        ForEach(filtered) { app in
                            AppTileView(
                                app: app,
                                iconLoader: controller.iconLoader,
                                onTap: {
                                    controller.launchApp(app)
                                    if switchToRemoteOnLaunch {
                                        selectedTab = .remote
                                    }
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
                #if os(macOS)
                .frame(height: appsScrollHeight)
                #else
                .frame(maxHeight: .infinity)
                .scrollDismissesKeyboard(.interactively)
                #endif
            }
        }
    }

    #if os(macOS)
    /// Computes a taller height for the Apps grid without affecting the Remote tab,
    /// capping the total Apps panel height at 50% of the active screen's height.
    private var appsScrollHeight: CGFloat {
        let screenH = hostScreenHeight > 0 ? hostScreenHeight : (NSScreen.main?.frame.height ?? 900)
        // Header + tab bar + search field + footer + vertical paddings/spacings ≈ 166pt
        let nonGridChrome: CGFloat = 166
        let maxScrollH = max(240, floor(screenH * 0.5) - nonGridChrome)
        let rowCount = max(1, Int(ceil(Double(controller.apps.count) / 4.0)))
        let contentH = CGFloat(rowCount) * 74 + 8
        return min(max(240, contentH), maxScrollH)
    }
    #endif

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

            #if os(macOS)
            Text("⌥⌘T")
                .font(.system(size: 10, design: .monospaced))
                .foregroundColor(.secondary.opacity(0.7))
            #endif
        }
    }

    // MARK: - Device Picker Popover

    private func platformTint(_ platform: TVPlatform) -> Color {
        switch platform {
        case .appleTV: return .white.opacity(0.9)
        case .samsung: return Color(red: 0.30, green: 0.62, blue: 1.0)
        case .roku: return Color(red: 0.68, green: 0.42, blue: 1.0)
        case .fireTV: return Color(red: 1.0, green: 0.56, blue: 0.18)
        case .lg: return Color(red: 0.94, green: 0.25, blue: 0.45)
        case .androidTV: return Color(red: 0.22, green: 0.80, blue: 0.66)
        case .vizio: return Color(red: 0.95, green: 0.76, blue: 0.25)
        case .sony: return Color(red: 0.58, green: 0.68, blue: 0.98)
        }
    }

    private var devicePickerPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            #if os(macOS)
            HStack {
                Text("Nearby TVs")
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
            #endif

            if controller.devices.isEmpty {
                if controller.localNetworkDenied {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Local Network permission is turned off. Enable it in Settings → Privacy & Security → Local Network so Dan's TV Remote can find TVs on your Wi-Fi.")
                            .font(.caption)
                            .foregroundColor(.orange)
                        #if os(iOS)
                        Button("Open iOS Settings") {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        }
                        .controlSize(.small)
                        .buttonStyle(.borderedProminent)
                        #endif
                    }
                    .padding(.vertical, 6)
                } else {
                    Text(controller.isScanning ? "Scanning Wi-Fi & local network..." : "No TVs discovered yet.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .padding(.vertical, 6)
                }
            } else {
                ForEach(controller.devices) { device in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Image(systemName: device.platform.symbolName)
                                .font(.system(size: 13))
                                .foregroundColor(platformTint(device.platform))
                                .frame(width: 22, height: 22)
                                .background(platformTint(device.platform).opacity(0.14))
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 5) {
                                    Text(device.name)
                                        .font(.system(size: 13, weight: .medium))
                                        .lineLimit(1)
                                    Text(device.platform.shortBadge)
                                        .font(.system(size: 9, weight: .semibold))
                                        .foregroundColor(platformTint(device.platform))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(platformTint(device.platform).opacity(0.14))
                                        .clipShape(Capsule())
                                }
                                Text("\(device.model) • \(device.address)")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            if controller.connectedDevice?.id == device.id {
                                Button("Disconnect") {
                                    Task { await controller.disconnect() }
                                }
                                .controlSize(.small)
                            } else if device.paired {
                                Button("Connect") {
                                    showDevicePicker = false
                                    Task { await controller.connect(device: device) }
                                }
                                .controlSize(.small)
                                .buttonStyle(.borderedProminent)
                            } else {
                                Button((device.platform == .samsung && device.servicePort != 8000) || device.platform == .lg ? "Allow" : "Pair") {
                                    showDevicePicker = false
                                    Task { await controller.startPairing(device: device) }
                                }
                                .controlSize(.small)
                                .buttonStyle(.borderedProminent)
                            }
                        }

                        // Per-platform status & secondary actions
                        HStack(spacing: 10) {
                            switch device.platform {
                            case .appleTV:
                                if device.companionPaired {
                                    if controller.connectedDevice?.id == device.id {
                                        if controller.isAirPlayConnected {
                                            Label("Now Playing Active", systemImage: "checkmark.circle.fill")
                                                .font(.caption2)
                                                .foregroundColor(.green.opacity(0.9))
                                        } else {
                                            Button("Reconnect Now Playing") {
                                                Task { await controller.reconnectAirPlay() }
                                            }
                                            .platformLinkButton()
                                            .font(.caption2)
                                        }
                                    } else if !device.airplayPaired {
                                        Button("Pair AirPlay (Now Playing)") {
                                            showDevicePicker = false
                                            Task { await controller.startPairing(device: device, target: .airplay) }
                                        }
                                        .platformLinkButton()
                                        .font(.caption2)
                                    }
                                    Button("Unpair") {
                                        Task { await controller.unpair(device: device) }
                                    }
                                    .platformLinkButton(color: .red)
                                    .font(.caption2)
                                }
                            case .samsung:
                                if device.samsungTokenSaved {
                                    Label(device.servicePort == 8000 ? "Paired" : "Authorized", systemImage: "checkmark.circle.fill")
                                        .font(.caption2)
                                        .foregroundColor(.green.opacity(0.9))
                                    Button("Unpair") {
                                        Task { await controller.unpair(device: device) }
                                    }
                                    .platformLinkButton(color: .red)
                                    .font(.caption2)
                                } else {
                                    Text(device.servicePort == 8000 ? "4-digit PIN pairing" : "Tap Allow, then accept on TV")
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                }
                            case .roku:
                                Label("Ready (No PIN needed)", systemImage: "checkmark.circle.fill")
                                    .font(.caption2)
                                    .foregroundColor(.green.opacity(0.9))
                            case .fireTV, .androidTV:
                                Button(device.fireTVUseADB ? "Mode: ADB (Switch to PIN)" : "Mode: Native PIN (Switch to ADB)") {
                                    Task { await controller.toggleFireTVADBMode(for: device) }
                                }
                                .platformLinkButton()
                                .font(.caption2)
                                if device.fireTVTokenSaved || device.androidTVPaired || device.fireTVUseADB {
                                    Button("Unpair") {
                                        Task { await controller.unpair(device: device) }
                                    }
                                    .platformLinkButton(color: .red)
                                    .font(.caption2)
                                }
                            case .lg:
                                if device.lgClientKeySaved {
                                    Label("Authorized", systemImage: "checkmark.circle.fill")
                                        .font(.caption2)
                                        .foregroundColor(.green.opacity(0.9))
                                    Button("Unpair") {
                                        Task { await controller.unpair(device: device) }
                                    }
                                    .platformLinkButton(color: .red)
                                    .font(.caption2)
                                } else {
                                    Text("Tap Allow, then accept on TV")
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                }
                            case .vizio:
                                if device.vizioTokenSaved {
                                    Label("Paired", systemImage: "checkmark.circle.fill")
                                        .font(.caption2)
                                        .foregroundColor(.green.opacity(0.9))
                                    Button("Unpair") {
                                        Task { await controller.unpair(device: device) }
                                    }
                                    .platformLinkButton(color: .red)
                                    .font(.caption2)
                                } else {
                                    Text("4-digit PIN pairing")
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                }
                            case .sony:
                                if device.sonyPaired {
                                    Label("Paired", systemImage: "checkmark.circle.fill")
                                        .font(.caption2)
                                        .foregroundColor(.green.opacity(0.9))
                                    Button("Unpair") {
                                        Task { await controller.unpair(device: device) }
                                    }
                                    .platformLinkButton(color: .red)
                                    .font(.caption2)
                                } else {
                                    Text("4-digit PIN or Pre-Shared Key")
                                        .font(.caption2)
                                        .foregroundColor(.secondary)
                                }
                            }
                        }
                        .padding(.leading, 30)
                    }
                    .padding(.vertical, 2)
                }
            }

            Divider()

            HStack(spacing: 6) {
                TextField("Manual IP (any supported TV)", text: $manualIP)
                    .textFieldStyle(.roundedBorder)
                    .font(.caption)
                    #if os(iOS)
                    .keyboardType(.numbersAndPunctuation)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    #endif
                Button("Find") {
                    Task { await controller.scanDevices(manualHost: manualIP) }
                }
                .controlSize(.small)
                .disabled(manualIP.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        #if os(macOS)
        .padding(12)
        .frame(width: 336)
        #else
        .frame(maxWidth: .infinity, alignment: .leading)
        #endif
    }

    // MARK: - Pairing / TV Authorization Sheet

    private var pairingSheet: some View {
        VStack(spacing: 14) {
            Image(systemName: controller.pairingTarget.symbolName)
                .font(.system(size: 28))
                .foregroundColor(.accentColor)

            Text(controller.pairingTarget.title)
                .font(.headline)

            Text(controller.pairingTarget.subtitle)
                .font(.caption)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)

            if controller.pairingTarget.requiresPinInput {
                TextField(controller.pairingTarget.pinPlaceholder, text: $pinInput)
                    .textFieldStyle(.roundedBorder)
                    .multilineTextAlignment(.center)
                    .font(.system(size: 20, weight: .bold, design: .monospaced))
                    .frame(width: 140)
                    #if os(iOS)
                    .keyboardType(
                        controller.pairingTarget == .androidTVPin || controller.pairingTarget == .sonyPin
                            ? .asciiCapable
                            : .numberPad
                    )
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.characters)
                    #endif
                    .onSubmit { submitPin() }
            } else {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Waiting for approval on TV...")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .padding(.vertical, 6)
            }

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
                if controller.pairingTarget.requiresPinInput {
                    Button(controller.isSubmittingPin ? "Pairing..." : "Pair") {
                        submitPin()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(controller.isSubmittingPin || pinInput.trimmingCharacters(in: .whitespaces).count < controller.pairingTarget.minPinLength)
                }
            }
        }
        .padding(20)
        #if os(macOS)
        .frame(width: 300)
        #else
        .frame(maxWidth: 360)
        #endif
    }

    private func submitPin() {
        let code = pinInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard code.count >= controller.pairingTarget.minPinLength else { return }
        pinInput = ""
        Task { await controller.finishPairing(pin: code) }
    }
}
