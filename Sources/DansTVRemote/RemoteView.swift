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

/// Responsive layout metrics for the main remote panel.
/// macOS uses fixed compact popover metrics; iOS scales smoothly from compact iPhone SE
/// up to large Pro Max displays (and adapts cleanly when the keyboard or scrub bar is shown).
struct RemoteLayoutMetrics {
    let clickpadDiameter: CGFloat
    let centerDiameter: CGFloat
    let clickpadChevronSize: CGFloat
    let buttonHeight: CGFloat
    let buttonIconSize: CGFloat
    let matrixVSpacing: CGFloat
    let matrixHSpacing: CGFloat
    let utilityHeight: CGFloat
    let utilityIconSize: CGFloat
    let utilityLabelSize: CGFloat
    let skipPillWidth: CGFloat
    let skipPillWidthCompact: CGFloat
    let sectionSpacing: CGFloat
    let nowPlayingArtSize: CGFloat
    let nowPlayingTitleSize: CGFloat
    let nowPlayingSubtitleSize: CGFloat
    let badgeFontSize: CGFloat
    let tabFontSize: CGFloat
    let tabVerticalPadding: CGFloat
    let headerTitleSize: CGFloat
    let headerButtonSize: CGFloat

    static let macOS = RemoteLayoutMetrics(
        clickpadDiameter: 220,
        centerDiameter: 94,
        clickpadChevronSize: 15,
        buttonHeight: 46,
        buttonIconSize: 16,
        matrixVSpacing: 10,
        matrixHSpacing: 12,
        utilityHeight: 38,
        utilityIconSize: 13,
        utilityLabelSize: 12,
        skipPillWidth: 66,
        skipPillWidthCompact: 48,
        sectionSpacing: 10,
        nowPlayingArtSize: 42,
        nowPlayingTitleSize: 12,
        nowPlayingSubtitleSize: 11,
        badgeFontSize: 10,
        tabFontSize: 11,
        tabVerticalPadding: 5,
        headerTitleSize: 13,
        headerButtonSize: 28
    )

    static func forIOS(
        availableWidth: CGFloat,
        availableHeight: CGFloat,
        hasKeyboardBar: Bool = false,
        hasScrubBar: Bool = false,
        includesHeaderAndTabs: Bool = true
    ) -> RemoteLayoutMetrics {
        let widthFactor = min(1.0, max(0.0, (availableWidth - 330) / 76))
        let heightFactor = min(1.0, max(0.0, (availableHeight - 600) / 230))
        let t = min(1.0, max(0.0, (widthFactor * 0.55) + (heightFactor * 0.45)))

        let sectionSpacing = round(10 + t * 2)            // 10 .. 12
        let buttonHeight = round(52 + t * 10)             // 52 .. 62
        let matrixVSpacing = round(10 + t * 2)            // 10 .. 12
        let matrixHSpacing = round(12 + t * 3)            // 12 .. 15
        let utilityHeight = round(44 + t * 6)             // 44 .. 50
        let nowPlayingArtSize = round(42 + t * 10)        // 42 .. 52
        let headerButtonSize = round(34 + t * 4)          // 34 .. 38
        let tabVerticalPadding = round(6 + t * 2)         // 6 .. 8

        let headerTabsHeight: CGFloat = includesHeaderAndTabs ? (headerButtonSize + (tabVerticalPadding * 2 + 22) + 22) : 0
        let nowPlayingHeight: CGFloat = nowPlayingArtSize + 22 + (hasScrubBar ? 30 : 0)
        let matrixHeight: CGFloat = (buttonHeight * 3) + (matrixVSpacing * 2) + 4
        let keyboardHeight: CGFloat = hasKeyboardBar ? 46 : 0
        let gapsCount: CGFloat = includesHeaderAndTabs ? 7 : 5
        let fixedHeight = headerTabsHeight + nowPlayingHeight + matrixHeight + keyboardHeight + utilityHeight + (sectionSpacing * gapsCount) + 12

        let maxClickpadByHeight = max(172, availableHeight - fixedHeight)
        let maxClickpadByWidth = max(210, availableWidth - 36)
        let targetClickpad = round(246 + t * 72)          // 246 .. 318
        let clickpadDiameter = round(min(targetClickpad, min(maxClickpadByWidth, maxClickpadByHeight)))
        let centerDiameter = round(clickpadDiameter * 0.425)

        return RemoteLayoutMetrics(
            clickpadDiameter: clickpadDiameter,
            centerDiameter: centerDiameter,
            clickpadChevronSize: round(16 + t * 4),       // 16 .. 20
            buttonHeight: buttonHeight,
            buttonIconSize: round(17 + t * 4),            // 17 .. 21
            matrixVSpacing: matrixVSpacing,
            matrixHSpacing: matrixHSpacing,
            utilityHeight: utilityHeight,
            utilityIconSize: round(14 + t * 3),           // 14 .. 17
            utilityLabelSize: round(12 + t * 2),          // 12 .. 14
            skipPillWidth: round(66 + t * 14),            // 66 .. 80
            skipPillWidthCompact: round(50 + t * 10),     // 50 .. 60
            sectionSpacing: sectionSpacing,
            nowPlayingArtSize: nowPlayingArtSize,
            nowPlayingTitleSize: round(13 + t * 2),       // 13 .. 15
            nowPlayingSubtitleSize: round(11 + t * 2),    // 11 .. 13
            badgeFontSize: round(10 + t * 2),             // 10 .. 12
            tabFontSize: round(12 + t * 2),               // 12 .. 14
            tabVerticalPadding: tabVerticalPadding,
            headerTitleSize: round(14 + t * 2),           // 14 .. 16
            headerButtonSize: headerButtonSize
        )
    }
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

    @State private var selectedTab: RemoteTab = {
        if CommandLine.arguments.contains("--demo-tab-tv") { return .tvControls }
        if CommandLine.arguments.contains("--demo-tab-apps") { return .apps }
        return .remote
    }()
    @State private var showDevicePicker = false
    @State private var showKeyboardBar = false
    @State private var showShortcutsSheet = false
    @State private var showTVExtrasPanel = CommandLine.arguments.contains("--demo-extras")
    @State private var textInput = ""
    @State private var manualIP = ""
    @State private var pinInput = ""
    @State private var editingGroupId: String? = nil
    @State private var editingGroupName = ""
    @State private var editingDeviceId: String? = nil
    @State private var editingDeviceName = ""
    @State private var collapsedGroupIds: Set<String> = Set(
        UserDefaults.standard.stringArray(forKey: "collapsedDeviceGroupIds") ?? []
    )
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
    @ObservedObject private var updater = UpdateController.shared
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
            mainContent(metrics: .macOS)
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
                GeometryReader { geo in
                    let hPad: CGFloat = geo.size.width >= 410 ? 20 : 18
                    let contentW = max(280, min(460, geo.size.width) - hPad * 2)
                    let contentH = max(420, geo.size.height - 20)
                    let hasScrub = (controller.nowPlaying?.totalTime ?? 0) > 0
                    let metrics = RemoteLayoutMetrics.forIOS(
                        availableWidth: contentW,
                        availableHeight: contentH,
                        hasKeyboardBar: showKeyboardBar,
                        hasScrubBar: hasScrub,
                        includesHeaderAndTabs: true
                    )
                    mainContent(metrics: metrics)
                        .padding(.horizontal, hPad)
                        .padding(.top, 8)
                        .padding(.bottom, 12)
                        .frame(maxWidth: 460, maxHeight: .infinity)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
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
                mobileDevicePickerList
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

    private func mainContent(metrics: RemoteLayoutMetrics) -> some View {
        VStack(spacing: metrics.sectionSpacing) {
            headerBar(metrics: metrics)
            tabPicker(metrics: metrics)

            if selectedTab == .remote {
                nowPlayingPanel(metrics: metrics)
                #if os(iOS)
                Spacer(minLength: 2)
                #endif
                siriClickpadArea(metrics: metrics)
                #if os(iOS)
                Spacer(minLength: 2)
                #endif
                siriButtonMatrix(metrics: metrics)
                if showKeyboardBar {
                    keyboardInputBar
                }
                remoteUtilityRow(showExtrasButton: true, metrics: metrics)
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
            let isLandscape = geo.size.width > geo.size.height && geo.size.width >= 900
            let showThreeColumns = isLandscape && hasExtendedControls
            let remoteColWidth = showThreeColumns
                ? min(380, max(320, geo.size.width * 0.32))
                : min(400, max(330, geo.size.width * 0.45))
            let hasScrub = (controller.nowPlaying?.totalTime ?? 0) > 0
            let remoteMetrics = RemoteLayoutMetrics.forIOS(
                availableWidth: remoteColWidth - 32,
                availableHeight: max(520, geo.size.height - 108),
                hasKeyboardBar: showKeyboardBar,
                hasScrubBar: hasScrub,
                includesHeaderAndTabs: false
            )

            VStack(spacing: 14) {
                headerBar(metrics: remoteMetrics)
                    .padding(.horizontal, 4)

                HStack(alignment: .top, spacing: 16) {
                    // Column 1: Main Remote (always visible)
                    VStack(spacing: remoteMetrics.sectionSpacing) {
                        nowPlayingPanel(metrics: remoteMetrics)
                        Spacer(minLength: 4)
                        siriClickpadArea(metrics: remoteMetrics)
                        Spacer(minLength: 4)
                        siriButtonMatrix(metrics: remoteMetrics)
                        if showKeyboardBar {
                            keyboardInputBar
                        }
                        remoteUtilityRow(showExtrasButton: false, metrics: remoteMetrics)
                    }
                    .padding(16)
                    .frame(width: remoteColWidth)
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

    private func headerBar(metrics: RemoteLayoutMetrics) -> some View {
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
                            .font(.system(size: max(10, metrics.headerTitleSize - 3), weight: .semibold))
                            .foregroundColor(platformTint(dev.platform))
                    }
                    Text(controller.connectedDevice?.name ?? "Select TV")
                        .font(.system(size: metrics.headerTitleSize, weight: .semibold))
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: max(10, metrics.headerTitleSize - 3), weight: .semibold))
                        .foregroundColor(.secondary)
                }
                .padding(.horizontal, metrics.headerButtonSize > 30 ? 12 : 10)
                .padding(.vertical, metrics.headerButtonSize > 30 ? 8 : 6)
                .background(Color.white.opacity(0.08))
                .clipShape(Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(controller.connectedDevice.map { "Selected TV: \($0.name)" } ?? "Select TV")
            .accessibilityHint("Opens list of nearby TVs on your Wi-Fi")
            #if os(macOS)
            .popover(isPresented: $showDevicePicker, arrowEdge: .bottom) {
                devicePickerPopover
            }
            #endif

            Spacer(minLength: 4)

            HStack(spacing: metrics.headerButtonSize > 30 ? 8 : 6) {
                PowerButton(
                    isConnected: controller.connectedDevice != nil,
                    diameter: metrics.headerButtonSize,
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

                settingsMenu(circleSize: metrics.headerButtonSize)
            }
        }
    }

    private func settingsMenu(circleSize: CGFloat) -> some View {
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
            if updater.isUpdaterAvailable {
                Divider()
                Button("Check for Updates...") {
                    updater.checkForUpdates()
                }
                .disabled(!updater.canCheckForUpdates)
                Toggle("Check for Updates Automatically", isOn: Binding(
                    get: { updater.automaticallyChecksForUpdates },
                    set: { updater.setAutomaticallyChecksForUpdates($0) }
                ))
                Text(updater.currentVersionDisplay)
            }
            #endif
            if controller.isDemoMode {
                Divider()
                Button("Exit Demo TV") {
                    Task { await controller.disconnect() }
                }
            } else if let dev = controller.connectedDevice, dev.platform != .roku {
                Divider()
                Button("Unpair \(dev.name)", role: .destructive) {
                    Task { await controller.unpair(device: dev) }
                }
            } else if controller.connectedDevice == nil {
                Divider()
                Button("Try Demo TV") {
                    Task { await controller.connectDemoTV() }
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

    private func tabPicker(metrics: RemoteLayoutMetrics) -> some View {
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
                        .font(.system(size: metrics.tabFontSize, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, metrics.tabVerticalPadding)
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

    private func nowPlayingPanel(metrics: RemoteLayoutMetrics) -> some View {
        let np = controller.nowPlaying
        let trimmedTitle = np?.title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = (trimmedTitle?.isEmpty == false) ? trimmedTitle : nil
        let trimmedArtist = np?.artist?.trimmingCharacters(in: .whitespacesAndNewlines)
        let artist = (trimmedArtist?.isEmpty == false) ? trimmedArtist : nil
        let trimmedApp = np?.appName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let appName = (trimmedApp?.isEmpty == false) ? trimmedApp : nil
        let rawState = np?.deviceState
        let isActivelyPlaying = (rawState == "Playing" || rawState == "Paused" || rawState == "Loading" || rawState == "Seeking")
        let artSize = metrics.nowPlayingArtSize
        let artRadius = max(9, round(artSize * 0.21))

        return VStack(spacing: 6) {
            if controller.connectedDevice == nil {
                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: artRadius, style: .continuous)
                        .fill(Color.white.opacity(0.05))
                        .frame(width: artSize, height: artSize)
                        .overlay(
                            Image(systemName: "tv.slash")
                                .font(.system(size: round(artSize * 0.38)))
                                .foregroundColor(.secondary.opacity(0.75))
                        )

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Not Connected")
                            .font(.system(size: metrics.nowPlayingTitleSize, weight: .semibold))
                            .foregroundColor(.white.opacity(0.7))
                            .lineLimit(1)
                        Text("Select a TV above")
                            .font(.system(size: metrics.nowPlayingSubtitleSize))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }

                    Spacer()

                    statusBadge(text: "Offline", dotColor: .orange.opacity(0.85), muted: true, fontSize: metrics.badgeFontSize)
                }
            } else if let dev = controller.connectedDevice, !controller.currentCapabilities.contains(.nowPlaying) {
                // Clean TV status card for platforms without local Now Playing telemetry (Samsung Tizen, Fire TV Native)
                HStack(spacing: 10) {
                    RoundedRectangle(cornerRadius: artRadius, style: .continuous)
                        .fill(platformTint(dev.platform).opacity(0.16))
                        .frame(width: artSize, height: artSize)
                        .overlay(
                            Image(systemName: dev.platform.symbolName)
                                .font(.system(size: round(artSize * 0.42)))
                                .foregroundColor(platformTint(dev.platform))
                        )

                    VStack(alignment: .leading, spacing: 2) {
                        Text(dev.name)
                            .font(.system(size: metrics.nowPlayingTitleSize, weight: .semibold))
                            .lineLimit(1)
                        Text("\(dev.model) • \(dev.os)")
                            .font(.system(size: max(10, metrics.nowPlayingSubtitleSize - 1)))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }

                    Spacer()

                    if (dev.platform == .fireTV || dev.platform == .androidTV) && dev.adbAvailable && !dev.fireTVUseADB {
                        Button("ADB") {
                            Task { await controller.toggleFireTVADBMode(for: dev) }
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: metrics.badgeFontSize, weight: .semibold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.orange.opacity(0.22))
                        .clipShape(Capsule())
                        .platformHelp("Switch to ADB mode for Now Playing & full installed app list")
                    } else {
                        statusBadge(text: dev.platform.shortBadge, dotColor: .green, muted: false, fontSize: metrics.badgeFontSize)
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
                        NowPlayingArtworkView(np: np, iconLoader: controller.iconLoader, size: artSize)
                    }
                    .buttonStyle(.plain)
                    .platformHelp("Click to Play/Pause")

                    VStack(alignment: .leading, spacing: 2) {
                        Text(displayTitle)
                            .font(.system(size: metrics.nowPlayingTitleSize, weight: .semibold))
                            .lineLimit(1)
                        if let displaySubtitle {
                            Text(displaySubtitle)
                                .font(.system(size: metrics.nowPlayingSubtitleSize))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }
                    }

                    Spacer()

                    if let state = rawState {
                        statusBadge(
                            text: state,
                            dotColor: state == "Playing" ? .green : (state == "Paused" ? .orange.opacity(0.85) : .white.opacity(0.6)),
                            muted: false,
                            fontSize: metrics.badgeFontSize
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
                        .font(.system(size: max(9, metrics.badgeFontSize - 1), design: .monospaced))
                        .foregroundColor(.secondary)
                    }
                }
            } else {
                // Connected, nothing actively playing (either idle on Home or idle inside an app)
                HStack(spacing: 10) {
                    if let np, np.appId != nil {
                        NowPlayingArtworkView(np: np, iconLoader: controller.iconLoader, size: artSize)
                            .opacity(0.8)
                    } else {
                        RoundedRectangle(cornerRadius: artRadius, style: .continuous)
                            .fill(Color.white.opacity(0.06))
                            .frame(width: artSize, height: artSize)
                            .overlay(
                                Image(systemName: "appletv.fill")
                                    .font(.system(size: round(artSize * 0.40)))
                                    .foregroundColor(.white.opacity(0.35))
                            )
                    }

                    VStack(alignment: .leading, spacing: 2) {
                        Text("Nothing Playing")
                            .font(.system(size: metrics.nowPlayingTitleSize, weight: .semibold))
                            .foregroundColor(.white.opacity(0.7))
                            .lineLimit(1)
                        Text(appName ?? (controller.connectedDevice?.platform == .appleTV
                            ? (controller.isAirPlayConnected ? "Apple TV is idle" : "Remote ready")
                            : "\(controller.connectedDevice?.platform.displayName ?? "TV") is idle"))
                            .font(.system(size: metrics.nowPlayingSubtitleSize))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }

                    Spacer()

                    statusBadge(text: "Idle", dotColor: nil, muted: true, fontSize: metrics.badgeFontSize)
                }
            }
        }
        .padding(artSize >= 48 ? 12 : 10)
        .background(Color.white.opacity(isActivelyPlaying ? 0.07 : 0.045))
        .clipShape(RoundedRectangle(cornerRadius: artSize >= 48 ? 14 : 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: artSize >= 48 ? 14 : 12, style: .continuous)
                .stroke(Color.white.opacity(isActivelyPlaying ? 0.10 : 0.06), lineWidth: 0.75)
        )
    }

    private func statusBadge(text: String, dotColor: Color?, muted: Bool, fontSize: CGFloat = 10) -> some View {
        HStack(spacing: 4) {
            if let dotColor {
                Circle()
                    .fill(dotColor)
                    .frame(width: fontSize >= 12 ? 6 : 5, height: fontSize >= 12 ? 6 : 5)
            }
            Text(text)
                .font(.system(size: fontSize, weight: .medium))
                .foregroundColor(muted ? .secondary : .white.opacity(0.9))
        }
        .padding(.horizontal, fontSize >= 12 ? 9 : 7)
        .padding(.vertical, fontSize >= 12 ? 4 : 3)
        .background(Color.white.opacity(muted ? 0.06 : 0.11))
        .clipShape(Capsule())
    }

    private func formatTime(_ seconds: Int) -> String {
        let m = seconds / 60
        let s = seconds % 60
        return String(format: "%d:%02d", m, s)
    }

    // MARK: - Siri Remote Circular Clickpad (60Hz Touchpad + D-Pad Ring)

    private func siriClickpadArea(metrics: RemoteLayoutMetrics) -> some View {
        let diameter: CGFloat = metrics.clickpadDiameter
        let centerDiameter: CGFloat = metrics.centerDiameter
        let armDepth: CGFloat = (diameter - centerDiameter) / 2
        let armSpan: CGFloat = round(centerDiameter * 0.92)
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
                ringDirectionIndicator(symbol: "chevron.up", action: "up", width: armSpan, height: armDepth, fontSize: metrics.clickpadChevronSize)
                HStack(spacing: 0) {
                    ringDirectionIndicator(symbol: "chevron.left", action: "left", width: armDepth, height: armSpan, fontSize: metrics.clickpadChevronSize)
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
                    ringDirectionIndicator(symbol: "chevron.right", action: "right", width: armDepth, height: armSpan, fontSize: metrics.clickpadChevronSize)
                }
                ringDirectionIndicator(symbol: "chevron.down", action: "down", width: armSpan, height: armDepth, fontSize: metrics.clickpadChevronSize)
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
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Navigation Clickpad")
        .accessibilityHint("Tap edges to navigate, tap center to select, or swipe to scroll")
        .accessibilityAddTraits(.isButton)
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

    private func ringDirectionIndicator(symbol: String, action: String, width: CGFloat, height: CGFloat, fontSize: CGFloat = 16) -> some View {
        let isActive = lastFeedback == action || controller.activeScrollDirection == action || clickpadPressZone == action
        return Image(systemName: symbol)
            .font(.system(size: fontSize, weight: .bold))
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

    private func siriButtonMatrix(metrics: RemoteLayoutMetrics) -> some View {
        let buttonHeight: CGFloat = metrics.buttonHeight
        let iconSize: CGFloat = metrics.buttonIconSize
        let vSpacing: CGFloat = metrics.matrixVSpacing
        let hSpacing: CGFloat = metrics.matrixHSpacing
        let rockerHeight: CGFloat = buttonHeight * 2 + vSpacing
        let cornerRadius: CGFloat = buttonHeight / 2

        return VStack(spacing: vSpacing) {
            // Row 1: Back (<) | TV / Home
            HStack(spacing: hSpacing) {
                siriPillButton(
                    symbol: "chevron.backward",
                    label: "Back (Esc / ⌫)",
                    height: buttonHeight,
                    iconSize: iconSize,
                    highlighted: lastFeedback == "menu"
                ) {
                    controller.sendCommand("menu")
                    flashFeedback("menu")
                }

                HoldActionPillButton(
                    symbol: "tv",
                    height: buttonHeight,
                    iconSize: iconSize,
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
                        iconSize: iconSize,
                        highlighted: lastFeedback == "playPause"
                    ) {
                        controller.sendCommand("play_pause")
                        flashFeedback("playPause")
                    }

                    siriPillButton(
                        symbol: "speaker.slash.fill",
                        label: "Mute (M)",
                        height: buttonHeight,
                        iconSize: iconSize,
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
                            .font(.system(size: iconSize, weight: .semibold))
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
                            .font(.system(size: iconSize, weight: .semibold))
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
        iconSize: CGFloat = 16,
        highlighted: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        let hoverKey = "pill_\(symbol)"
        let isHovered = hoveredControl == hoverKey
        return Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: iconSize, weight: .medium))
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

    private func remoteUtilityRow(showExtrasButton: Bool, metrics: RemoteLayoutMetrics) -> some View {
        let hasExtras = showExtrasButton && hasExtendedControls
        let utilityHeight: CGFloat = metrics.utilityHeight
        let skipWidth: CGFloat = hasExtras ? metrics.skipPillWidthCompact : metrics.skipPillWidth
        return HStack(spacing: hasExtras ? 7 : 10) {
            smallPillButton(
                symbol: "gobackward.10",
                help: "Skip Back / Rewind",
                width: skipWidth,
                height: utilityHeight,
                iconSize: metrics.utilityIconSize + 2,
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
                        .font(.system(size: metrics.utilityIconSize, weight: .medium))
                    Text(hasExtras ? "Type" : "Keyboard")
                        .font(.system(size: hasExtras ? max(11, metrics.utilityLabelSize - 1) : metrics.utilityLabelSize, weight: .medium))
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
                            .font(.system(size: max(12, metrics.utilityIconSize - 1), weight: .medium))
                        Text("TV")
                            .font(.system(size: max(11, metrics.utilityLabelSize - 1), weight: .semibold))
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
                width: skipWidth,
                height: utilityHeight,
                iconSize: metrics.utilityIconSize + 2,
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
        iconSize: CGFloat = 15,
        highlighted: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        let hoverKey = "small_\(symbol)"
        let isHovered = hoveredControl == hoverKey
        return Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: iconSize, weight: .medium))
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
        case .hisense: return Color(red: 0.00, green: 0.72, blue: 0.68)
        case .philips: return Color(red: 0.28, green: 0.56, blue: 0.98)
        case .panasonic: return Color(red: 0.20, green: 0.45, blue: 0.92)
        case .vestel: return Color(red: 0.92, green: 0.36, blue: 0.32)
        case .sharp: return Color(red: 0.96, green: 0.28, blue: 0.28)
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
                    VStack(alignment: .leading, spacing: 8) {
                        Text(controller.isScanning ? "Scanning Wi-Fi & local network..." : "No TVs discovered yet.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        if controller.isDemoMode {
                            Button("Exit Demo TV") {
                                showDevicePicker = false
                                Task { await controller.disconnect() }
                            }
                            .controlSize(.small)
                            .buttonStyle(.bordered)
                        } else {
                            Button("Try Demo TV") {
                                showDevicePicker = false
                                Task { await controller.connectDemoTV() }
                            }
                            .controlSize(.small)
                            .buttonStyle(.bordered)
                        }
                    }
                    .padding(.vertical, 6)
                }
            } else {
                #if os(macOS)
                ScrollView(.vertical, showsIndicators: true) {
                    deviceGroupsList
                }
                .frame(maxHeight: 420)
                #else
                deviceGroupsList
                #endif
            }

            if controller.hiddenDeviceCount > 0 {
                HStack(spacing: 6) {
                    Image(systemName: "eye.slash")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    Text("\(controller.hiddenDeviceCount) hidden device\(controller.hiddenDeviceCount == 1 ? "" : "s")")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    Spacer()
                    Button("Show Hidden") {
                        controller.unhideAllDevices()
                    }
                    .platformLinkButton()
                    .font(.caption2)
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
        .frame(width: 348)
        #else
        .frame(maxWidth: .infinity, alignment: .leading)
        #endif
        .onDisappear {
            editingGroupId = nil
            editingGroupName = ""
            editingDeviceId = nil
            editingDeviceName = ""
        }
    }

    private func isGroupCollapsed(_ groupId: String) -> Bool {
        collapsedGroupIds.contains(groupId)
    }

    private func toggleGroupCollapsed(_ groupId: String) {
        withAnimation(.easeInOut(duration: 0.2)) {
            if collapsedGroupIds.contains(groupId) {
                collapsedGroupIds.remove(groupId)
            } else {
                collapsedGroupIds.insert(groupId)
                if let group = controller.deviceGroups.first(where: { $0.id == groupId }),
                   group.devices.contains(where: { $0.id == editingDeviceId }) {
                    editingDeviceId = nil
                }
            }
        }
        UserDefaults.standard.set(Array(collapsedGroupIds), forKey: "collapsedDeviceGroupIds")
    }

    #if os(iOS)
    private func canUnpair(_ device: TVDevice) -> Bool {
        switch device.platform {
        case .appleTV: return device.companionPaired
        case .samsung: return device.samsungTokenSaved
        case .fireTV, .androidTV: return device.fireTVTokenSaved || device.androidTVPaired || device.fireTVUseADB
        case .lg: return device.lgClientKeySaved
        case .vizio: return device.vizioTokenSaved
        case .sony: return device.sonyPaired
        case .hisense: return device.hisensePaired
        case .philips: return device.servicePort != 1925 && device.philipsPaired
        case .panasonic: return device.os.contains("PIN") && device.panasonicPaired
        case .sharp: return device.os.contains("Login") && device.sharpPaired
        case .roku, .vestel: return false
        }
    }
    #endif

    private var deviceGroupsList: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(controller.deviceGroups) { group in
                let collapsed = isGroupCollapsed(group.id)
                VStack(alignment: .leading, spacing: 6) {
                    deviceGroupHeader(group)

                    if !collapsed {
                        ForEach(group.devices) { device in
                            devicePickerRow(device)
                        }
                    }
                }
                .padding(8)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.white.opacity(group.isCurrentNetwork ? 0.055 : 0.03))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color.white.opacity(group.isCurrentNetwork ? 0.12 : 0.06), lineWidth: 1)
                )
            }
        }
    }

    #if os(iOS)
    private var mobileDevicePickerList: some View {
        List {
            if controller.devices.isEmpty {
                Section {
                    if controller.localNetworkDenied {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("Local Network permission is turned off. Enable it in Settings → Privacy & Security → Local Network so Dan's TV Remote can find TVs on your Wi-Fi.")
                                .font(.caption)
                                .foregroundColor(.orange)
                            Button("Open iOS Settings") {
                                if let url = URL(string: UIApplication.openSettingsURLString) {
                                    UIApplication.shared.open(url)
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                        .padding(.vertical, 4)
                    } else {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(controller.isScanning ? "Scanning Wi-Fi & local network..." : "No TVs discovered yet.")
                                .font(.subheadline)
                                .foregroundColor(.secondary)
                            if controller.isDemoMode {
                                Button("Exit Demo TV") {
                                    showDevicePicker = false
                                    Task { await controller.disconnect() }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            } else {
                                Button("Try Demo TV") {
                                    showDevicePicker = false
                                    Task { await controller.connectDemoTV() }
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                        .padding(.vertical, 4)
                    }
                }
                .listRowBackground(Color.white.opacity(0.06))
            } else {
                ForEach(controller.deviceGroups) { group in
                    Section {
                        if !isGroupCollapsed(group.id) {
                            ForEach(group.devices) { device in
                                mobileDeviceRow(device)
                                    .listRowBackground(
                                        controller.connectedDevice?.id == device.id
                                            ? Color.green.opacity(0.10)
                                            : Color.white.opacity(0.06)
                                    )
                            }
                        }
                    } header: {
                        deviceGroupHeader(group)
                            .textCase(nil)
                    }
                }
            }

            if controller.hiddenDeviceCount > 0 {
                Section {
                    HStack(spacing: 8) {
                        Image(systemName: "eye.slash")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Text("\(controller.hiddenDeviceCount) hidden device\(controller.hiddenDeviceCount == 1 ? "" : "s")")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                        Spacer()
                        Button("Show Hidden") {
                            controller.unhideAllDevices()
                        }
                        .font(.subheadline.weight(.medium))
                    }
                }
                .listRowBackground(Color.white.opacity(0.06))
            }

            Section {
                HStack(spacing: 8) {
                    TextField("Manual IP (any supported TV)", text: $manualIP)
                        .font(.subheadline)
                        .keyboardType(.numbersAndPunctuation)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .onSubmit {
                            guard !manualIP.trimmingCharacters(in: .whitespaces).isEmpty else { return }
                            Task { await controller.scanDevices(manualHost: manualIP) }
                        }
                    Button("Find") {
                        Task { await controller.scanDevices(manualHost: manualIP) }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(manualIP.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            } header: {
                Text("Add by IP")
            } footer: {
                Text("Tap a TV to connect or pair. Swipe right to rename or switch modes, swipe left to disconnect, unpair, or hide — or press & hold any TV.")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            .listRowBackground(Color.white.opacity(0.06))
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Color(red: 0.09, green: 0.09, blue: 0.11).ignoresSafeArea())
        .refreshable {
            await controller.scanDevices()
        }
        .onDisappear {
            editingGroupId = nil
            editingGroupName = ""
            editingDeviceId = nil
            editingDeviceName = ""
        }
    }

    private func mobileStatusLine(for device: TVDevice) -> (text: String, color: Color)? {
        let isConnected = controller.connectedDevice?.id == device.id
        if isConnected {
            if device.platform == .appleTV && controller.isAirPlayConnected {
                return ("Connected • Now Playing Active", .green.opacity(0.95))
            }
            return ("Connected", .green.opacity(0.95))
        }
        switch device.platform {
        case .appleTV:
            if device.companionPaired {
                return (device.airplayPaired ? "Paired" : "Paired • Swipe right for AirPlay", .green.opacity(0.85))
            }
            return ("Tap to Pair (4-digit PIN)", .secondary)
        case .samsung:
            if device.samsungTokenSaved {
                return (device.servicePort == 8000 ? "Paired" : "Authorized", .green.opacity(0.85))
            }
            return (device.servicePort == 8000 ? "Tap to Pair (4-digit PIN)" : "Tap to Allow on TV", .secondary)
        case .roku:
            return ("Ready (No PIN needed)", .green.opacity(0.85))
        case .fireTV, .androidTV:
            let mode = device.fireTVUseADB ? "ADB" : "Native PIN"
            return (device.paired ? "Ready • Mode: \(mode)" : "Tap to Pair • Mode: \(mode)", device.paired ? .green.opacity(0.85) : .secondary)
        case .lg:
            return device.lgClientKeySaved ? ("Authorized", .green.opacity(0.85)) : ("Tap to Allow on TV", .secondary)
        case .vizio, .hisense:
            return device.paired ? ("Paired", .green.opacity(0.85)) : ("Tap to Pair (4-digit PIN)", .secondary)
        case .sony:
            return device.sonyPaired ? ("Paired", .green.opacity(0.85)) : ("Tap to Pair (PIN / PSK)", .secondary)
        case .philips:
            if device.servicePort == 1925 { return ("Instant Control (HTTP)", .green.opacity(0.85)) }
            return device.philipsPaired ? ("Paired", .green.opacity(0.85)) : ("Tap to Pair (4-digit PIN)", .secondary)
        case .panasonic:
            if !device.os.contains("PIN") { return ("Instant Control (No PIN)", .green.opacity(0.85)) }
            return device.panasonicPaired ? ("Paired", .green.opacity(0.85)) : ("Tap to Pair (4-digit PIN)", .secondary)
        case .vestel:
            return ("Instant Control (No PIN)", .green.opacity(0.85))
        case .sharp:
            if !device.os.contains("Login") { return ("Instant Control (Port 10002)", .green.opacity(0.85)) }
            return device.sharpPaired ? ("Signed In", .green.opacity(0.85)) : ("Tap to Sign In", .secondary)
        }
    }

    @ViewBuilder
    private func mobileDeviceRow(_ device: TVDevice) -> some View {
        let isConnected = controller.connectedDevice?.id == device.id
        VStack(alignment: .leading, spacing: 6) {
            Button {
                guard editingDeviceId != device.id else { return }
                if isConnected {
                    showDevicePicker = false
                } else if device.paired {
                    showDevicePicker = false
                    Task { await controller.connect(device: device) }
                } else {
                    showDevicePicker = false
                    Task { await controller.startPairing(device: device) }
                }
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: device.platform.symbolName)
                        .font(.system(size: 15))
                        .foregroundColor(platformTint(device.platform))
                        .frame(width: 28, height: 28)
                        .background(platformTint(device.platform).opacity(0.16))
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(device.name)
                                .font(.system(size: 15, weight: .medium))
                                .foregroundColor(.primary)
                                .lineLimit(1)
                            Text(device.platform.shortBadge)
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(platformTint(device.platform))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(platformTint(device.platform).opacity(0.15))
                                .clipShape(Capsule())
                        }
                        Text("\(device.model) • \(device.address)")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                        if let status = mobileStatusLine(for: device) {
                            Text(status.text)
                                .font(.caption2)
                                .foregroundColor(status.color)
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 6)

                    if isConnected {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 20))
                            .foregroundColor(.green)
                    } else if !device.paired {
                        Text((device.platform == .samsung && device.servicePort != 8000) || device.platform == .lg ? "Allow" : "Pair")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(.accentColor)
                    } else {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.secondary.opacity(0.6))
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if editingDeviceId == device.id {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        TextField(device.originalName, text: $editingDeviceName)
                            .textFieldStyle(.roundedBorder)
                            .font(.subheadline)
                            .onSubmit {
                                controller.renameDevice(device, customName: editingDeviceName)
                                editingDeviceId = nil
                            }
                        Button {
                            controller.renameDevice(device, customName: editingDeviceName)
                            editingDeviceId = nil
                        } label: {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.title3)
                                .foregroundColor(.green)
                        }
                        .buttonStyle(.plain)

                        Button {
                            editingDeviceId = nil
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.title3)
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain)
                    }

                    if device.isCustomName {
                        Button("Reset to default (\(device.originalName))") {
                            controller.renameDevice(device, customName: "")
                            editingDeviceId = nil
                        }
                        .font(.caption)
                    }
                }
                .padding(.top, 2)
            }
        }
        .padding(.vertical, 2)
        // Swipe Right (leading edge): Rename + Platform helper (AirPlay / ADB mode)
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            Button {
                editingGroupId = nil
                editingDeviceName = device.isCustomName ? device.name : ""
                editingDeviceId = device.id
            } label: {
                Label("Rename", systemImage: "pencil")
            }
            .tint(.blue)

            if device.platform == .appleTV && device.companionPaired {
                if isConnected && !controller.isAirPlayConnected {
                    Button {
                        Task { await controller.reconnectAirPlay() }
                    } label: {
                        Label("AirPlay", systemImage: "airplayvideo")
                    }
                    .tint(.indigo)
                } else if !isConnected && !device.airplayPaired {
                    Button {
                        showDevicePicker = false
                        Task { await controller.startPairing(device: device, target: .airplay) }
                    } label: {
                        Label("AirPlay", systemImage: "airplayvideo")
                    }
                    .tint(.indigo)
                }
            } else if device.platform == .fireTV || device.platform == .androidTV {
                Button {
                    Task { await controller.toggleFireTVADBMode(for: device) }
                } label: {
                    Label(
                        device.fireTVUseADB ? "Use PIN" : "Use ADB",
                        systemImage: device.fireTVUseADB ? "key.fill" : "terminal"
                    )
                }
                .tint(.orange)
            }
        }
        // Swipe Left (trailing edge): Disconnect (when connected), Unpair (when paired), Hide
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button {
                Task { await controller.hideDevice(device) }
            } label: {
                Label("Hide", systemImage: "eye.slash")
            }
            .tint(.gray)

            if canUnpair(device) {
                Button(role: .destructive) {
                    Task { await controller.unpair(device: device) }
                } label: {
                    Label("Unpair", systemImage: "link.badge.minus")
                }
                .tint(.red)
            }

            if isConnected {
                Button {
                    Task { await controller.disconnect() }
                } label: {
                    Label("Disconnect", systemImage: "bolt.slash.fill")
                }
                .tint(.orange)
            }
        }
        // Long-press context menu mirroring all actions for iPad trackpad & touch discoverability
        .contextMenu {
            if isConnected {
                Button {
                    Task { await controller.disconnect() }
                } label: {
                    Label("Disconnect", systemImage: "bolt.slash.fill")
                }
            } else if device.paired {
                Button {
                    showDevicePicker = false
                    Task { await controller.connect(device: device) }
                } label: {
                    Label("Connect", systemImage: "tv.fill")
                }
            } else {
                Button {
                    showDevicePicker = false
                    Task { await controller.startPairing(device: device) }
                } label: {
                    Label(
                        (device.platform == .samsung && device.servicePort != 8000) || device.platform == .lg ? "Allow on TV" : "Pair TV",
                        systemImage: "link.badge.plus"
                    )
                }
            }

            Button {
                editingGroupId = nil
                editingDeviceName = device.isCustomName ? device.name : ""
                editingDeviceId = device.id
            } label: {
                Label("Rename TV", systemImage: "pencil")
            }

            if device.isCustomName {
                Button {
                    controller.renameDevice(device, customName: "")
                } label: {
                    Label("Reset Name (\(device.originalName))", systemImage: "arrow.uturn.backward")
                }
            }

            if device.platform == .appleTV && device.companionPaired {
                if isConnected && !controller.isAirPlayConnected {
                    Button {
                        Task { await controller.reconnectAirPlay() }
                    } label: {
                        Label("Reconnect Now Playing (AirPlay)", systemImage: "airplayvideo")
                    }
                } else if !isConnected && !device.airplayPaired {
                    Button {
                        showDevicePicker = false
                        Task { await controller.startPairing(device: device, target: .airplay) }
                    } label: {
                        Label("Pair AirPlay (Now Playing)", systemImage: "airplayvideo")
                    }
                }
            } else if device.platform == .fireTV || device.platform == .androidTV {
                Button {
                    Task { await controller.toggleFireTVADBMode(for: device) }
                } label: {
                    Label(
                        device.fireTVUseADB ? "Switch to Native PIN Mode" : "Switch to ADB Mode",
                        systemImage: device.fireTVUseADB ? "key.fill" : "terminal"
                    )
                }
            }

            Divider()

            Button {
                Task { await controller.hideDevice(device) }
            } label: {
                Label("Hide Device", systemImage: "eye.slash")
            }

            if canUnpair(device) {
                Button(role: .destructive) {
                    Task { await controller.unpair(device: device) }
                } label: {
                    Label("Unpair TV", systemImage: "link.badge.minus")
                }
            }
        }
    }
    #endif

    @ViewBuilder
    private func deviceGroupHeader(_ group: TVDeviceGroup) -> some View {
        if editingGroupId == group.id {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    TextField(group.defaultName, text: $editingGroupName)
                        .textFieldStyle(.roundedBorder)
                        .font(.caption)
                        .onSubmit {
                            controller.renameDeviceGroup(subnetKey: group.id, customName: editingGroupName)
                            editingGroupId = nil
                        }
                    Button {
                        controller.renameDeviceGroup(subnetKey: group.id, customName: editingGroupName)
                        editingGroupId = nil
                    } label: {
                        Image(systemName: "checkmark.circle.fill")
                            .foregroundColor(.green)
                    }
                    .buttonStyle(.plain)
                    .help("Save group name")

                    Button {
                        editingGroupId = nil
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundColor(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Cancel")
                }

                HStack(spacing: 8) {
                    Text(group.subnetLabel)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                    if group.isCustomName {
                        Button("Reset to default (\(group.defaultName))") {
                            controller.renameDeviceGroup(subnetKey: group.id, customName: "")
                            editingGroupId = nil
                        }
                        .platformLinkButton()
                        .font(.caption2)
                    }
                }
            }
            .padding(.bottom, 2)
        } else {
            let collapsed = isGroupCollapsed(group.id)
            HStack(spacing: 6) {
                Button {
                    toggleGroupCollapsed(group.id)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(.secondary)
                            .frame(width: 12)

                        Image(systemName: group.isCurrentNetwork ? "wifi" : "network")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundColor(group.isCurrentNetwork ? .green : .secondary)

                        Text(group.name)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.primary)
                            .lineLimit(1)

                        if !group.name.localizedCaseInsensitiveContains(group.subnetLabel) {
                            Text(group.subnetLabel)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                        }

                        if group.isCurrentNetwork {
                            Text("Current")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundColor(.green)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1)
                                .background(Color.green.opacity(0.16))
                                .clipShape(Capsule())
                        }

                        if collapsed {
                            Text("\(group.devices.count)")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundColor(.secondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1)
                                .background(Color.white.opacity(0.08))
                                .clipShape(Capsule())
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(collapsed ? "Expand device group" : "Collapse device group")

                Spacer(minLength: 4)

                Button {
                    editingDeviceId = nil
                    editingGroupName = group.isCustomName ? group.name : ""
                    editingGroupId = group.id
                } label: {
                    Image(systemName: "pencil")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Rename device group")
            }
        }
    }

    private func devicePickerRow(_ device: TVDevice) -> some View {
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
                Spacer(minLength: 4)
                Button {
                    editingGroupId = nil
                    if editingDeviceId == device.id {
                        editingDeviceId = nil
                    } else {
                        editingDeviceName = device.isCustomName ? device.name : ""
                        editingDeviceId = device.id
                    }
                } label: {
                    Image(systemName: "pencil")
                        .font(.system(size: 11))
                        .foregroundColor(editingDeviceId == device.id ? .accentColor : .secondary)
                        .frame(width: 22, height: 22)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Rename TV")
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

            if editingDeviceId == device.id {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        TextField(device.originalName, text: $editingDeviceName)
                            .textFieldStyle(.roundedBorder)
                            .font(.caption)
                            .onSubmit {
                                controller.renameDevice(device, customName: editingDeviceName)
                                editingDeviceId = nil
                            }
                        Button {
                            controller.renameDevice(device, customName: editingDeviceName)
                            editingDeviceId = nil
                        } label: {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundColor(.green)
                        }
                        .buttonStyle(.plain)
                        .help("Save TV name")

                        Button {
                            editingDeviceId = nil
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(.plain)
                        .help("Cancel")
                    }

                    if device.isCustomName {
                        Button("Reset to default (\(device.originalName))") {
                            controller.renameDevice(device, customName: "")
                            editingDeviceId = nil
                        }
                        .platformLinkButton()
                        .font(.caption2)
                    }
                }
                .padding(.leading, 30)
                .padding(.top, 2)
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
                case .hisense:
                    if device.hisensePaired {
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
                case .philips:
                    if device.servicePort == 1925 {
                        Label("Instant Control (HTTP)", systemImage: "bolt.fill")
                            .font(.caption2)
                            .foregroundColor(.green.opacity(0.9))
                    } else if device.philipsPaired {
                        Label("Paired", systemImage: "checkmark.circle.fill")
                            .font(.caption2)
                            .foregroundColor(.green.opacity(0.9))
                        Button("Unpair") {
                            Task { await controller.unpair(device: device) }
                        }
                        .platformLinkButton(color: .red)
                        .font(.caption2)
                    } else {
                        Text("4-digit PIN pairing (JointSpace v6)")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                case .panasonic:
                    if !device.os.contains("PIN") {
                        Label("Instant Control (No PIN)", systemImage: "bolt.fill")
                            .font(.caption2)
                            .foregroundColor(.green.opacity(0.9))
                    } else if device.panasonicPaired {
                        Label("Paired", systemImage: "checkmark.circle.fill")
                            .font(.caption2)
                            .foregroundColor(.green.opacity(0.9))
                        Button("Unpair") {
                            Task { await controller.unpair(device: device) }
                        }
                        .platformLinkButton(color: .red)
                        .font(.caption2)
                    } else {
                        Text("4-digit PIN pairing (Encrypted)")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                case .vestel:
                    Label("Instant Control (No PIN)", systemImage: "bolt.fill")
                        .font(.caption2)
                        .foregroundColor(.green.opacity(0.9))
                case .sharp:
                    if !device.os.contains("Login") {
                        Label("Instant Control (Port 10002)", systemImage: "bolt.fill")
                            .font(.caption2)
                            .foregroundColor(.green.opacity(0.9))
                    } else if device.sharpPaired {
                        Label("Signed In", systemImage: "checkmark.circle.fill")
                            .font(.caption2)
                            .foregroundColor(.green.opacity(0.9))
                        Button("Unpair") {
                            Task { await controller.unpair(device: device) }
                        }
                        .platformLinkButton(color: .red)
                        .font(.caption2)
                    } else {
                        Text("AQUOS Remote Control login")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                }
                Spacer(minLength: 4)
                Button("Hide") {
                    Task { await controller.hideDevice(device) }
                }
                .platformLinkButton(color: .secondary)
                .font(.caption2)
                .help("Hide this device from the list")
            }
            .padding(.leading, 30)
        }
        .padding(.vertical, 2)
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
