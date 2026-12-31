import SwiftUI
import WatchKit

struct WatchRemoteView: View {
    @ObservedObject var client: WatchSessionClient
    @State private var selectedTab: Int = 0
    @State private var crownValue: Double = 0
    @State private var crownAccumulator = WatchCrownStepAccumulator(initialValue: 0, stepThreshold: 1.0)

    private let surfaceColor = Color(red: 0.11, green: 0.14, blue: 0.21)
    private let elevatedColor = Color(red: 0.16, green: 0.21, blue: 0.30)
    private let accentCyan = Color(red: 0.22, green: 0.74, blue: 0.97)
    private let accentGreen = Color(red: 0.29, green: 0.87, blue: 0.50)

    var body: some View {
        ZStack(alignment: .top) {
            TabView(selection: $selectedTab) {
                coreRemotePage
                    .tag(0)
                mediaAndPowerPage
                    .tag(1)
                devicesAndAppsPage
                    .tag(2)
            }
            .tabViewStyle(.page)
            .onAppear {
                client.requestState()
            }

            if let volumeText = client.volumeOverlayText {
                overlayPill(icon: "speaker.wave.2.fill", text: volumeText, tint: accentCyan)
                    .padding(.top, 2)
                    .transition(.opacity.combined(with: .scale(scale: 0.92)))
            } else if let toast = client.statusToast {
                overlayPill(icon: "tv.fill", text: toast, tint: .white)
                    .padding(.top, 2)
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.15), value: client.volumeOverlayText)
        .animation(.easeOut(duration: 0.15), value: client.statusToast)
    }

    // MARK: - Page 1: Core Remote + Digital Crown Volume

    private var coreRemotePage: some View {
        GeometryReader { geo in
            let compact = geo.size.width < 175 || geo.size.height < 185
            let rightColWidth: CGFloat = compact ? 40 : 46
            let hGap: CGFloat = compact ? 5 : 7
            let availablePadWidth = geo.size.width - rightColWidth - hGap - 8
            let availablePadHeight = geo.size.height - (compact ? 36 : 42)
            let padSize = max(92, min(availablePadWidth, availablePadHeight, 134))

            VStack(spacing: compact ? 5 : 8) {
                // Header: TV name (tap to switch) + Mute
                HStack(spacing: 4) {
                    Button {
                        selectedTab = 2
                    } label: {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(statusDotColor)
                                .frame(width: 6, height: 6)
                            Text(client.snapshot.connectedDeviceName ?? (client.isPhoneReachable ? "Select TV" : "iPhone Needed"))
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundColor(.white)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(surfaceColor)
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)

                    Spacer(minLength: 2)

                    Button {
                        client.toggleMute()
                    } label: {
                        Image(systemName: "speaker.slash.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.white)
                            .frame(width: 28, height: 24)
                            .background(surfaceColor)
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Mute")
                }

                // Side-by-side: Swipe + Tap Clickpad on Left, 3 Large Stacked Action Buttons on Right
                HStack(alignment: .center, spacing: hGap) {
                    ZStack {
                        Circle()
                            .fill(surfaceColor)
                            .overlay(
                                Circle()
                                    .stroke(Color.white.opacity(0.12), lineWidth: 1)
                            )
                            .frame(width: padSize, height: padSize)

                        // Directional chevrons
                        VStack {
                            dpadTapButton(icon: "chevron.up", action: "up", haptic: .directionUp)
                            Spacer()
                            dpadTapButton(icon: "chevron.down", action: "down", haptic: .directionDown)
                        }
                        .frame(height: padSize - 6)

                        HStack {
                            dpadTapButton(icon: "chevron.left", action: "left", haptic: .click)
                            Spacer()
                            dpadTapButton(icon: "chevron.right", action: "right", haptic: .click)
                        }
                        .frame(width: padSize - 6)

                        // Center OK button
                        Button {
                            client.sendCommand("select", haptic: .click)
                        } label: {
                            Circle()
                                .fill(elevatedColor)
                                .overlay(
                                    Circle()
                                        .stroke(accentCyan.opacity(0.85), lineWidth: 1.5)
                                )
                                .frame(width: padSize * 0.42, height: padSize * 0.42)
                                .overlay(
                                    Text("OK")
                                        .font(.system(size: compact ? 11 : 13, weight: .bold))
                                        .foregroundColor(.white)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                    .gesture(
                        DragGesture(minimumDistance: 14)
                            .onEnded { value in
                                let dx = value.translation.width
                                let dy = value.translation.height
                                if abs(dx) > abs(dy) {
                                    client.sendCommand(dx > 0 ? "right" : "left", haptic: .click)
                                } else {
                                    client.sendCommand(dy > 0 ? "down" : "up", haptic: dy > 0 ? .directionDown : .directionUp)
                                }
                            }
                    )

                    // Right column: Back, Play/Pause, Home stacked cleanly
                    VStack(spacing: compact ? 5 : 6) {
                        sideActionButton(icon: "arrow.backward", label: "Back") {
                            client.sendCommand("menu", haptic: .click)
                        }
                        sideActionButton(
                            icon: client.snapshot.nowPlaying?.isPlaying == true ? "pause.fill" : "playpause.fill",
                            label: "Play Pause",
                            tint: accentCyan
                        ) {
                            client.sendCommand("play_pause", haptic: .click)
                        }
                        sideActionButton(icon: "tv", label: "Home") {
                            client.sendCommand("home", haptic: .click)
                        }
                    }
                    .frame(width: rightColWidth, height: padSize)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .padding(.horizontal, 4)
            .padding(.bottom, 10)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .focusable(true)
        .digitalCrownRotation(
            $crownValue,
            from: -10_000,
            through: 10_000,
            by: 1.0,
            sensitivity: .medium,
            isContinuous: true,
            isHapticFeedbackEnabled: true
        )
        .onChange(of: crownValue) { _, newValue in
            let steps = crownAccumulator.consume(newValue: newValue)
            guard steps != 0 else { return }
            let action = steps > 0 ? "volume_up" : "volume_down"
            let haptic: WKHapticType = steps > 0 ? .directionUp : .directionDown
            for _ in 0..<abs(steps) {
                client.sendCommand(action, haptic: haptic)
            }
        }
    }

    // MARK: - Page 2: Now Playing, Volume & Power

    private var mediaAndPowerPage: some View {
        ScrollView {
            VStack(spacing: 8) {
                // Now Playing Card
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Image(systemName: "play.tv.fill")
                            .font(.system(size: 11))
                            .foregroundColor(accentCyan)
                        Text(client.snapshot.connectedDeviceName ?? "No TV Connected")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                        Spacer()
                        if let np = client.snapshot.nowPlaying {
                            Text(np.stateLabel)
                                .font(.system(size: 9, weight: .bold))
                                .foregroundColor(np.isPlaying ? accentGreen : (np.isActive ? accentCyan : .secondary))
                        }
                    }

                    Text(client.snapshot.nowPlaying?.title ?? "Nothing Playing")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundColor(.white)
                        .lineLimit(2)

                    if let sub = client.snapshot.nowPlaying?.subtitle, !sub.isEmpty {
                        Text(sub)
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(9)
                .background(surfaceColor)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                // Media transport
                HStack(spacing: 6) {
                    remoteActionPill(icon: "gobackward.10", label: "Back 10s") {
                        client.sendCommand("skip_backward")
                    }
                    remoteActionPill(
                        icon: client.snapshot.nowPlaying?.isPlaying == true ? "pause.fill" : "play.fill",
                        label: "Play Pause",
                        tint: accentCyan
                    ) {
                        client.sendCommand("play_pause")
                    }
                    remoteActionPill(icon: "goforward.10", label: "Forward 10s") {
                        client.sendCommand("skip_forward")
                    }
                }

                // Explicit Volume buttons + Linked Audio badge
                VStack(spacing: 4) {
                    HStack(spacing: 6) {
                        remoteActionPill(icon: "speaker.wave.1.fill", label: "Volume Down") {
                            client.sendCommand("volume_down", haptic: .directionDown)
                        }
                        remoteActionPill(icon: "speaker.slash.fill", label: "Mute") {
                            client.toggleMute()
                        }
                        remoteActionPill(icon: "speaker.wave.3.fill", label: "Volume Up") {
                            client.sendCommand("volume_up", haptic: .directionUp)
                        }
                    }
                    if let audio = client.snapshot.linkedAudioName, !audio.isEmpty {
                        Text("Audio → \(audio)")
                            .font(.system(size: 10))
                            .foregroundColor(accentCyan)
                            .lineLimit(1)
                    } else {
                        Text("Tip: Turn Crown on Remote for volume")
                            .font(.system(size: 9))
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                    }
                }

                // Safe Wake / Sleep power row
                HStack(spacing: 6) {
                    Button {
                        client.sendCommand("turn_on", haptic: .success)
                    } label: {
                        Label("Wake", systemImage: "power")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .background(accentGreen.opacity(0.18))
                            .foregroundColor(accentGreen)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)

                    Button {
                        client.sendCommand("turn_off", haptic: .notification)
                    } label: {
                        Label("Sleep", systemImage: "moon.zzz.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 7)
                            .background(Color.red.opacity(0.20))
                            .foregroundColor(Color(red: 0.98, green: 0.45, blue: 0.45))
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 4)
            .padding(.bottom, 8)
        }
    }

    // MARK: - Page 3: TV / AVR Switcher & Quick App Launcher

    private var devicesAndAppsPage: some View {
        List {
            if !client.isPhoneReachable {
                Section {
                    Button {
                        client.requestState()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "iphone.radiowaves.left.and.right")
                                .foregroundColor(.orange)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Open iPhone App")
                                    .font(.system(size: 12, weight: .semibold))
                                Text("Tap to sync devices")
                                    .font(.system(size: 10))
                                    .foregroundColor(.secondary)
                            }
                        }
                    }
                }
            }

            Section {
                if client.snapshot.devices.isEmpty {
                    Text("No paired TVs synced yet. Open Dan's TV Remote on iPhone.")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                } else {
                    ForEach(client.snapshot.devices) { device in
                        Button {
                            client.connectDevice(id: device.id, name: device.name)
                            selectedTab = 0
                        } label: {
                            HStack(spacing: 7) {
                                Image(systemName: device.symbolName)
                                    .font(.system(size: 13))
                                    .foregroundColor(device.isConnected ? accentGreen : accentCyan)
                                    .frame(width: 18)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(device.name)
                                        .font(.system(size: 12, weight: .semibold))
                                        .lineLimit(1)
                                    Text(device.platformBadge)
                                        .font(.system(size: 10))
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                                if device.isConnected {
                                    Image(systemName: "checkmark.circle.fill")
                                        .font(.system(size: 13))
                                        .foregroundColor(accentGreen)
                                }
                            }
                        }
                    }
                }

                Button {
                    client.requestScan()
                } label: {
                    Label("Scan on iPhone", systemImage: "arrow.clockwise")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(accentCyan)
                }
            } header: {
                Text("TVs & Audio")
            }

            if !client.snapshot.apps.isEmpty {
                Section {
                    ForEach(client.snapshot.apps) { app in
                        Button {
                            client.launchApp(id: app.id, name: app.name)
                            selectedTab = 0
                        } label: {
                            HStack(spacing: 7) {
                                Image(systemName: "app.fill")
                                    .font(.system(size: 12))
                                    .foregroundColor(accentCyan)
                                Text(app.name)
                                    .font(.system(size: 12, weight: .medium))
                                    .lineLimit(1)
                            }
                        }
                    }
                } header: {
                    Text("Apps")
                }
            }
        }
    }

    // MARK: - Helpers

    private var statusDotColor: Color {
        if !client.isPhoneReachable { return .orange }
        return client.snapshot.connectedDeviceId != nil ? accentGreen : .gray
    }

    private func dpadTapButton(icon: String, action: String, haptic: WKHapticType) -> some View {
        Button {
            client.sendCommand(action, haptic: haptic)
        } label: {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .bold))
                .foregroundColor(.white.opacity(0.88))
                .frame(width: 30, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(action)
    }

    private func sideActionButton(
        icon: String,
        label: String,
        tint: Color = .white,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(tint)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(elevatedColor)
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(Color.white.opacity(0.08), lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func remoteActionPill(
        icon: String,
        label: String,
        tint: Color = .white,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(tint)
                .frame(maxWidth: .infinity)
                .frame(height: 30)
                .background(elevatedColor)
                .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private func overlayPill(icon: String, text: String, tint: Color) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(tint)
            Text(text)
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(.white)
                .lineLimit(1)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(Color.black.opacity(0.85))
        .overlay(Capsule().stroke(tint.opacity(0.45), lineWidth: 1))
        .clipShape(Capsule())
    }
}
