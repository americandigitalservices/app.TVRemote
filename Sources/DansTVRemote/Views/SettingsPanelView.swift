import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

enum SettingsPanelTab: String, CaseIterable, Identifiable {
    case settings = "Settings"
    #if os(macOS)
    case shortcuts = "Shortcuts"
    #endif
    case about = "About"

    var id: String { rawValue }

    var symbolName: String {
        switch self {
        case .settings: return "gearshape.fill"
        #if os(macOS)
        case .shortcuts: return "keyboard"
        #endif
        case .about: return "info.circle.fill"
        }
    }
}

enum AppInfoMetadata {
    static let appName = "Dan's TV Remote"
    static let organization = "American Digital Services"
    static let websiteURL = URL(string: "https://danstvremote.app")!
    static let authorURL = URL(string: "https://danhorning.com")!
    static let organizationURL = URL(string: "https://americandigitalservices.com")!
    static let githubURL = URL(string: "https://github.com/americandigitalservices/app.TVRemote")!
    static let releasesURL = URL(string: "https://github.com/americandigitalservices/app.TVRemote/releases")!
    static let issuesURL = URL(string: "https://github.com/americandigitalservices/app.TVRemote/issues")!
    static let privacyURL = URL(string: "https://github.com/americandigitalservices/app.TVRemote/blob/main/PRIVACY.md")!

    static var shortVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
    }

    static var buildVersion: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
    }

    static var versionSummary: String {
        "Version \(shortVersion) (\(buildVersion))"
    }

    static let supportedBrandNames: [String] = [
        "Apple TV", "Samsung", "LG", "Roku", "Fire TV", "Google TV",
        "Vizio", "Sony", "Hisense", "Philips", "Panasonic", "Vestel", "Sharp",
        "Denon/Marantz", "Yamaha", "Sonos", "Onkyo/Pioneer", "Samsung Audio", "LG Audio"
    ]
}

struct SettingsPanelView: View {
    @ObservedObject var controller: RemoteController
    @State private var selectedTab: SettingsPanelTab
    @Environment(\.dismiss) private var dismiss

    #if os(macOS)
    @ObservedObject private var updater = UpdateController.shared

    private let shortcutRows: [(key: String, action: String)] = [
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
    #endif

    init(controller: RemoteController, initialTab: SettingsPanelTab = .settings) {
        self.controller = controller
        self._selectedTab = State(initialValue: initialTab)
    }

    var body: some View {
        #if os(macOS)
        VStack(spacing: 12) {
            HStack {
                Label(selectedTab.rawValue, systemImage: selectedTab.symbolName)
                    .font(.system(size: 14, weight: .semibold))
                Spacer()
                Button("Done") { dismiss() }
                    .controlSize(.small)
            }

            tabPicker

            ScrollView(.vertical, showsIndicators: true) {
                tabContent
                    .padding(.vertical, 2)
            }
            .frame(maxHeight: 420)
        }
        .padding(16)
        .frame(width: 360)
        .background(Color(red: 0.10, green: 0.10, blue: 0.12))
        .foregroundColor(.white)
        .environment(\.colorScheme, .dark)
        #else
        NavigationStack {
            VStack(spacing: 12) {
                tabPicker
                    .padding(.horizontal, 16)
                    .padding(.top, 8)

                ScrollView(.vertical, showsIndicators: true) {
                    tabContent
                        .padding(.horizontal, 16)
                        .padding(.bottom, 24)
                }
            }
            .background(Color(red: 0.09, green: 0.09, blue: 0.11).ignoresSafeArea())
            .navigationTitle(selectedTab.rawValue)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .foregroundColor(.white)
        .preferredColorScheme(.dark)
        #endif
    }

    private var tabPicker: some View {
        HStack(spacing: 4) {
            ForEach(SettingsPanelTab.allCases) { tab in
                let isSelected = selectedTab == tab
                Button {
                    withAnimation(.easeInOut(duration: 0.15)) {
                        selectedTab = tab
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: tab.symbolName)
                            .font(.system(size: 11, weight: .semibold))
                        Text(tab.rawValue)
                            .font(.system(size: 12, weight: .semibold))
                    }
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
    }

    @ViewBuilder
    private var tabContent: some View {
        switch selectedTab {
        case .settings:
            settingsTabContent
        #if os(macOS)
        case .shortcuts:
            shortcutsTabContent
        #endif
        case .about:
            aboutTabContent
        }
    }

    // MARK: - Settings Tab

    private var settingsTabContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            #if os(macOS)
            settingsCard(title: "General & Input", icon: "macbook") {
                VStack(alignment: .leading, spacing: 10) {
                    Toggle("Launch at Login", isOn: Binding(
                        get: { controller.launchAtLogin },
                        set: { controller.setLaunchAtLogin($0) }
                    ))
                    .font(.system(size: 12))

                    Divider().background(Color.white.opacity(0.08))

                    Toggle("Global Hotkey (⌥⌘T)", isOn: Binding(
                        get: { controller.globalHotkeyEnabled },
                        set: { controller.setGlobalHotkeyEnabled($0) }
                    ))
                    .font(.system(size: 12))

                    Divider().background(Color.white.opacity(0.08))

                    VStack(alignment: .leading, spacing: 6) {
                        Toggle("Hardware Media Keys", isOn: Binding(
                            get: { controller.hardwareMediaKeysEnabled },
                            set: { controller.setHardwareMediaKeysEnabled($0) }
                        ))
                        .font(.system(size: 12))

                        if controller.hardwareMediaKeysEnabled && !controller.isAccessibilityGranted {
                            HStack(spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundColor(.orange)
                                    .font(.caption)
                                Text("Accessibility permission required")
                                    .font(.caption2)
                                    .foregroundColor(.orange)
                                Spacer()
                                Button("Grant...") {
                                    controller.requestAccessibilityForMediaKeys()
                                }
                                .controlSize(.small)
                                .buttonStyle(.bordered)
                            }
                            .padding(8)
                            .background(Color.orange.opacity(0.12))
                            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                    }

                    Divider().background(Color.white.opacity(0.08))

                    VStack(alignment: .leading, spacing: 6) {
                        Text("Clickpad Scroll Speed")
                            .font(.system(size: 12))
                        Picker("Clickpad Scroll Speed", selection: Binding(
                            get: { controller.scrollSpeed },
                            set: { controller.setScrollSpeed($0) }
                        )) {
                            ForEach(ScrollSpeed.allCases) { speed in
                                Text(speed.rawValue).tag(speed)
                            }
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    }
                }
            }

            if updater.isUpdaterAvailable {
                settingsCard(title: "Software Updates", icon: "arrow.triangle.2.circlepath") {
                    VStack(alignment: .leading, spacing: 10) {
                        Toggle("Check for Updates Automatically", isOn: Binding(
                            get: { updater.automaticallyChecksForUpdates },
                            set: { updater.setAutomaticallyChecksForUpdates($0) }
                        ))
                        .font(.system(size: 12))

                        Divider().background(Color.white.opacity(0.08))

                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(AppInfoMetadata.versionSummary)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                Text("Updates via GitHub Releases (Sparkle)")
                                    .font(.caption2)
                                    .foregroundColor(.secondary.opacity(0.8))
                            }
                            Spacer()
                            Button("Check Now...") {
                                updater.checkForUpdates()
                            }
                            .controlSize(.small)
                            .buttonStyle(.borderedProminent)
                            .disabled(!updater.canCheckForUpdates)
                        }
                    }
                }
            }
            #endif

            settingsCard(title: "Connected TV & Devices", icon: "tv") {
                VStack(alignment: .leading, spacing: 10) {
                    if controller.isDemoMode {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Demo TV Mode Active")
                                    .font(.system(size: 12, weight: .medium))
                                Text("Simulated TV for offline testing")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            Button("Exit Demo TV") {
                                dismiss()
                                Task { await controller.disconnect() }
                            }
                            .controlSize(.small)
                            .buttonStyle(.bordered)
                        }
                    } else if let dev = controller.connectedDevice {
                        HStack(spacing: 8) {
                            Image(systemName: dev.platform.symbolName)
                                .foregroundColor(.accentColor)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(dev.name)
                                    .font(.system(size: 12, weight: .semibold))
                                Text("\(dev.platform.displayName) • \(dev.address)")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                        }

                        HStack(spacing: 8) {
                            Button("Disconnect") {
                                Task { await controller.disconnect() }
                            }
                            .controlSize(.small)
                            .buttonStyle(.bordered)

                            if dev.platform != .roku && !dev.platform.isAudioDevice {
                                Button("Unpair TV", role: .destructive) {
                                    Task { await controller.unpair(device: dev) }
                                }
                                .controlSize(.small)
                                .buttonStyle(.bordered)
                            }
                        }

                        if !dev.platform.isAudioDevice && !controller.availableAudioDevices.isEmpty {
                            Divider().background(Color.white.opacity(0.08))
                            VStack(alignment: .leading, spacing: 6) {
                                Label("Linked Audio Output (Vol ± / Mute)", systemImage: "hifispeaker.fill")
                                    .font(.system(size: 12, weight: .medium))
                                Picker("Linked Audio Output", selection: Binding(
                                    get: { controller.linkedAudioDeviceForConnectedTV?.id ?? "" },
                                    set: { newId in
                                        controller.setLinkedAudioDevice(newId.isEmpty ? nil : newId, for: dev.id)
                                    }
                                )) {
                                    Text("TV Built-in Audio").tag("")
                                    ForEach(controller.availableAudioDevices) { audio in
                                        Text("\(audio.name) (\(audio.platform.shortBadge))").tag(audio.id)
                                    }
                                }
                                .labelsHidden()
                            }
                        }
                    } else {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("No TV Connected")
                                    .font(.system(size: 12, weight: .medium))
                                Text("Preview the interface offline anytime")
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                            }
                            Spacer()
                            Button("Try Demo TV") {
                                dismiss()
                                Task { await controller.connectDemoTV() }
                            }
                            .controlSize(.small)
                            .buttonStyle(.bordered)
                        }
                    }

                    Divider().background(Color.white.opacity(0.08))

                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Hidden Devices")
                                .font(.system(size: 12))
                            Text(
                                controller.hiddenDeviceCount == 0
                                    ? "No devices hidden"
                                    : "\(controller.hiddenDeviceCount) device\(controller.hiddenDeviceCount == 1 ? "" : "s") hidden from picker"
                            )
                            .font(.caption2)
                            .foregroundColor(.secondary)
                        }
                        Spacer()
                        if controller.hiddenDeviceCount > 0 {
                            Button("Show Hidden") {
                                controller.unhideAllDevices()
                            }
                            .controlSize(.small)
                            .buttonStyle(.bordered)
                        }
                    }

                    #if os(iOS)
                    if controller.localNetworkDenied {
                        Divider().background(Color.white.opacity(0.08))
                        HStack {
                            Text("Local Network access is disabled")
                                .font(.caption)
                                .foregroundColor(.orange)
                            Spacer()
                            Button("iOS Settings") {
                                if let url = URL(string: UIApplication.openSettingsURLString) {
                                    UIApplication.shared.open(url)
                                }
                            }
                            .controlSize(.small)
                            .buttonStyle(.borderedProminent)
                        }
                    }
                    #endif
                }
            }
        }
    }

    // MARK: - Shortcuts Tab (macOS)

    #if os(macOS)
    private var shortcutsTabContent: some View {
        settingsCard(title: "Keyboard & Trackpad Shortcuts", icon: "keyboard") {
            VStack(spacing: 7) {
                ForEach(shortcutRows, id: \.key) { row in
                    HStack {
                        Text(row.action)
                            .font(.system(size: 11.5))
                            .foregroundColor(.white.opacity(0.88))
                        Spacer()
                        Text(row.key)
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.white.opacity(0.10))
                            .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                    }
                }
            }
        }
    }
    #endif

    // MARK: - About Tab

    private var aboutTabContent: some View {
        VStack(spacing: 14) {
            VStack(spacing: 8) {
                appIconBadge
                    .frame(width: 68, height: 68)

                Text(AppInfoMetadata.appName)
                    .font(.system(size: 17, weight: .bold))

                Text(AppInfoMetadata.versionSummary)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 3)
                    .background(Color.white.opacity(0.08))
                    .clipShape(Capsule())

                Text("A fast, pure native Swift universal Wi-Fi TV remote for macOS, iPhone, iPad, and Apple Watch — built by a church media & AV tech director for multi-brand venues and homes. 100% local & private, zero ads.")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
            }
            .frame(maxWidth: .infinity)
            .padding(14)
            .background(Color.white.opacity(0.045))
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(Color.white.opacity(0.08), lineWidth: 1)
            )

            settingsCard(title: "Supported Ecosystems (13 TVs + 6 Audio)", icon: "wifi") {
                Text(AppInfoMetadata.supportedBrandNames.joined(separator: " • "))
                    .font(.caption)
                    .foregroundColor(.white.opacity(0.82))
                    .fixedSize(horizontal: false, vertical: true)
            }

            settingsCard(title: "Links & Source", icon: "link") {
                VStack(spacing: 8) {
                    aboutLinkRow(
                        title: "Website",
                        subtitle: "danstvremote.app",
                        icon: "globe",
                        url: AppInfoMetadata.websiteURL
                    )
                    Divider().background(Color.white.opacity(0.08))
                    aboutLinkRow(
                        title: "GitHub Repository",
                        subtitle: "americandigitalservices/app.TVRemote",
                        icon: "chevron.left.forwardslash.chevron.right",
                        url: AppInfoMetadata.githubURL
                    )
                    Divider().background(Color.white.opacity(0.08))
                    aboutLinkRow(
                        title: "Releases & Changelog",
                        subtitle: "Latest macOS builds and release notes",
                        icon: "shippingbox",
                        url: AppInfoMetadata.releasesURL
                    )
                    Divider().background(Color.white.opacity(0.08))
                    aboutLinkRow(
                        title: "Report an Issue / Request a TV",
                        subtitle: "GitHub Issues",
                        icon: "ladybug",
                        url: AppInfoMetadata.issuesURL
                    )
                    Divider().background(Color.white.opacity(0.08))
                    aboutLinkRow(
                        title: "Privacy Policy",
                        subtitle: "100% on-device local network control",
                        icon: "hand.raised.fill",
                        url: AppInfoMetadata.privacyURL
                    )
                    Divider().background(Color.white.opacity(0.08))
                    aboutLinkRow(
                        title: "Built by Dan Horning",
                        subtitle: "danhorning.com • americandigitalservices.com",
                        icon: "person.fill",
                        url: AppInfoMetadata.authorURL
                    )
                }
            }

            Text("© 2026 \(AppInfoMetadata.organization)")
                .font(.caption2)
                .foregroundColor(.secondary.opacity(0.8))
                .padding(.top, 2)
        }
    }

    @ViewBuilder
    private var appIconBadge: some View {
        #if os(macOS)
        if let appIcon = NSApp.applicationIconImage {
            Image(nsImage: appIcon)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        } else {
            fallbackAppIcon
        }
        #else
        if let icon = Self.loadIOSAppIcon() {
            Image(uiImage: icon)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        } else {
            fallbackAppIcon
        }
        #endif
    }

    private var fallbackAppIcon: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [Color(red: 0.16, green: 0.36, blue: 0.92), Color(red: 0.08, green: 0.16, blue: 0.42)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
            Image(systemName: "tv.and.mediabox")
                .font(.system(size: 30, weight: .semibold))
                .foregroundColor(.white)
        }
    }

    #if os(iOS)
    private static func loadIOSAppIcon() -> UIImage? {
        guard let icons = Bundle.main.infoDictionary?["CFBundleIcons"] as? [String: Any],
              let primary = icons["CFBundlePrimaryIcon"] as? [String: Any],
              let files = primary["CFBundleIconFiles"] as? [String],
              let name = files.last else {
            return nil
        }
        return UIImage(named: name)
    }
    #endif

    private func aboutLinkRow(title: String, subtitle: String, icon: String, url: URL) -> some View {
        Link(destination: url) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 13))
                    .foregroundColor(.accentColor)
                    .frame(width: 24, height: 24)
                    .background(Color.accentColor.opacity(0.14))
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundColor(.primary)
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }

                Spacer()

                Image(systemName: "arrow.up.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func settingsCard<Content: View>(
        title: String,
        icon: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: icon)
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundColor(.secondary)

            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.white.opacity(0.045))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(Color.white.opacity(0.08), lineWidth: 1)
        )
    }
}
