import Foundation
import AppKit
import ServiceManagement

enum ScrollSpeed: String, CaseIterable, Identifiable {
    case slow = "Slow"
    case normal = "Normal"
    case fast = "Fast"

    var id: String { rawValue }

    var scale: Double {
        switch self {
        case .slow: return 0.95
        case .normal: return 1.45
        case .fast: return 2.2
        }
    }

    var maxStep: Double {
        switch self {
        case .slow: return 26.0
        case .normal: return 36.0
        case .fast: return 52.0
        }
    }
}

enum PairingTarget: Equatable {
    case companion
    case airplay

    var title: String {
        switch self {
        case .companion: return "Pair Apple TV (Remote)"
        case .airplay: return "Pair Now Playing (AirPlay)"
        }
    }

    var subtitle: String {
        switch self {
        case .companion: return "Enter the 4-digit PIN shown on your TV."
        case .airplay: return "Enter the 4-digit AirPlay PIN shown on your TV for Now Playing artwork & scrub bar."
        }
    }
}

@MainActor
final class RemoteController: ObservableObject {
    @Published var isScanning = false
    @Published var isConnecting = false
    @Published var devices: [AppleTVDevice] = []
    @Published var connectedDevice: AppleTVDevice?
    @Published var isAirPlayConnected = false
    @Published var nowPlaying: NowPlayingInfo?
    @Published var apps: [TVApp] = []
    @Published var isKeyboardFocusedOnTV = false
    @Published var statusMessage: String?
    @Published var errorMessage: String?

    // Pairing sheet state
    @Published var pairingDevice: AppleTVDevice?
    @Published var pairingTarget: PairingTarget = .companion
    @Published var isPairingInProgress = false
    @Published var isSubmittingPin = false

    // Settings state
    @Published var launchAtLogin: Bool = false
    @Published var globalHotkeyEnabled: Bool = HotkeyManager.shared.isEnabled
    @Published var hardwareMediaKeysEnabled: Bool = HardwareMediaKeyInterceptor.shared.isEnabled
    @Published var isAccessibilityGranted: Bool = HardwareMediaKeyInterceptor.shared.isAccessibilityGranted
    @Published var scrollSpeed: ScrollSpeed = ScrollSpeed(
        rawValue: UserDefaults.standard.string(forKey: "clickpadScrollSpeed") ?? ""
    ) ?? .normal
    @Published var activeScrollDirection: String? = nil

    let iconLoader = AppIconLoader()

    private var companionClient: CompanionClient?
    private var airplayClient: AirPlayMRPClient?
    private var pairingCompanionClient: CompanionClient?
    private var pairingAirPlayClient: AirPlayMRPClient?
    private var nowPlayingTicker: Task<Void, Never>?
    private var isReconnectingCompanion = false
    private var isReconnectingAirPlay = false
    private var wakeObserver: NSObjectProtocol?
    private var lastHidTask: Task<Void, Never>?
    private var buttonDownTimestamps: [CompanionHidCommand: UInt64] = [:]

    // Continuous 60Hz touchpad streaming state
    private var touchActive = false
    private var touchLastTranslation = CGPoint.zero
    private var touchVirtualX: Double = 500
    private var touchVirtualY: Double = 500
    private var touchLastSendTime: TimeInterval = 0
    private var touchSeqID: UInt64 = 0
    private var scrollDirty = false
    private var scrollIdleEndTask: Task<Void, Never>?
    private var scrollLastDiscreteTime: TimeInterval = 0
    private var scrollPendingDX: Double = 0
    private var scrollPendingDY: Double = 0
    private var scrollSmoothedDX: Double = 0
    private var scrollSmoothedDY: Double = 0

    private var credentialsByDeviceId: [String: StoredDeviceCredentials] = [:]
    private var knownHosts: [String] = []
    private var appOrderByDeviceId: [String: [String]] = [:]

    private let configDir: URL
    private let credsFile: URL
    private let hostsFile: URL
    private let appOrderFile: URL
    private let lastDeviceKey = "lastConnectedDeviceId"

    init() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        self.configDir = home.appendingPathComponent(".config/apple-tv-remote", isDirectory: true)
        self.credsFile = configDir.appendingPathComponent("native_credentials.json")
        self.hostsFile = configDir.appendingPathComponent("known_hosts.json")
        self.appOrderFile = configDir.appendingPathComponent("app_order.json")
        self.launchAtLogin = (SMAppService.mainApp.status == .enabled)
        loadPersistence()
        installWakeObserver()
        Task {
            await scanDevices()
            await autoConnectLastDeviceIfAvailable()
        }
    }

    func shutdown() {
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
        nowPlayingTicker?.cancel()
        nowPlayingTicker = nil
        HotkeyManager.shared.unregister()
        HardwareMediaKeyInterceptor.shared.stop()
        let comp = companionClient
        let ap = airplayClient
        companionClient = nil
        airplayClient = nil
        Task {
            await comp?.disconnect()
            await ap?.disconnect()
        }
    }

    // MARK: - Settings

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
        } catch {
            errorMessage = "Login item error: \(error.localizedDescription)"
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
        }
    }

    func setScrollSpeed(_ speed: ScrollSpeed) {
        scrollSpeed = speed
        UserDefaults.standard.set(speed.rawValue, forKey: "clickpadScrollSpeed")
        statusMessage = "Clickpad scroll speed: \(speed.rawValue)"
    }

    func moveAppToTop(id: String) {
        guard let idx = apps.firstIndex(where: { $0.id == id }), idx > 0 else { return }
        let moved = apps.remove(at: idx)
        apps.insert(moved, at: 0)
        if let deviceId = connectedDevice?.id {
            appOrderByDeviceId[deviceId] = apps.map(\.id)
            saveAppOrder()
        }
    }

    func setGlobalHotkeyEnabled(_ enabled: Bool) {
        HotkeyManager.shared.isEnabled = enabled
        globalHotkeyEnabled = enabled
    }

    func setHardwareMediaKeysEnabled(_ enabled: Bool) {
        HardwareMediaKeyInterceptor.shared.isEnabled = enabled
        hardwareMediaKeysEnabled = enabled
        if enabled {
            requestAccessibilityForMediaKeys()
        } else {
            statusMessage = "Hardware media keys disabled"
        }
    }

    func refreshAccessibilityStatus(granted: Bool? = nil) {
        let current = granted ?? HardwareMediaKeyInterceptor.shared.isAccessibilityGranted
        if isAccessibilityGranted != current {
            isAccessibilityGranted = current
        }
    }

    func requestAccessibilityForMediaKeys() {
        let started = HardwareMediaKeyInterceptor.shared.start(promptForAccessibility: true)
        isAccessibilityGranted = HardwareMediaKeyInterceptor.shared.isAccessibilityGranted
        if started {
            statusMessage = "Hardware media keys active while remote is focused"
        } else {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                NSWorkspace.shared.open(url)
            }
            statusMessage = "Enable Dan's TV Remote in System Settings → Accessibility"
        }
    }

    private func installWakeObserver() {
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                await self?.handleSystemWake()
            }
        }
    }

    private func handleSystemWake() async {
        guard let device = connectedDevice else { return }
        AppLog.app.info("System woke from sleep; verifying connection to \(device.name, privacy: .public)")
        // Brief pause for Wi-Fi interface to re-associate after Mac wake
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        guard connectedDevice?.id == device.id else { return }
        await connect(device: device)
    }

    // MARK: - Persistence

    private func loadPersistence() {
        if let data = try? Data(contentsOf: credsFile),
           let decoded = try? JSONDecoder().decode([String: StoredDeviceCredentials].self, from: data) {
            credentialsByDeviceId = decoded
            // Ensure existing credential files are restricted to owner read/write (0600)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: credsFile.path)
        }
        if let data = try? Data(contentsOf: hostsFile),
           let decoded = try? JSONDecoder().decode([String].self, from: data) {
            knownHosts = decoded
        }
        if let data = try? Data(contentsOf: appOrderFile),
           let decoded = try? JSONDecoder().decode([String: [String]].self, from: data) {
            appOrderByDeviceId = decoded
        }
    }

    private func saveCredentials() {
        try? FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(credentialsByDeviceId) {
            try? data.write(to: credsFile, options: [.atomic])
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: credsFile.path)
        }
    }

    private func saveAppOrder() {
        try? FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(appOrderByDeviceId) {
            try? data.write(to: appOrderFile)
        }
    }

    private func rememberHost(_ host: String) {
        if !knownHosts.contains(host) {
            knownHosts.append(host)
            try? FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
            if let data = try? JSONEncoder().encode(knownHosts) {
                try? data.write(to: hostsFile)
            }
        }
    }

    // MARK: - Discovery

    func scanDevices(manualHost: String? = nil) async {
        isScanning = true
        errorMessage = nil
        defer { isScanning = false }

        let trimmed = manualHost?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let explicit = trimmed.isEmpty ? [] : [trimmed]

        let found = await DeviceDiscovery.scan(knownHosts: knownHosts, explicitHosts: explicit)
        for ep in found {
            rememberHost(ep.host)
        }

        var map: [String: AppleTVDevice] = explicit.isEmpty ? [:] : Dictionary(uniqueKeysWithValues: devices.map { ($0.id, $0) })
        for ep in found {
            let stored = credentialsByDeviceId[ep.deviceId]
            let dev = AppleTVDevice(
                id: ep.deviceId,
                name: ep.name,
                address: ep.host,
                model: ep.model,
                os: ep.os,
                companionPort: ep.companionPort,
                airplayPort: ep.airplayPort,
                companionPaired: stored?.companion != nil,
                airplayPaired: stored?.airplay != nil,
                connected: connectedDevice?.id == ep.deviceId
            )
            map[dev.id] = dev
        }
        devices = map.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        if devices.isEmpty {
            statusMessage = trimmed.isEmpty ? "No Apple TVs found on Wi-Fi" : "Could not reach \(trimmed)"
        } else {
            statusMessage = "Found \(devices.count) Apple TV(s)"
        }
    }

    private func autoConnectLastDeviceIfAvailable() async {
        guard connectedDevice == nil,
              let lastId = UserDefaults.standard.string(forKey: lastDeviceKey),
              let device = devices.first(where: { $0.id == lastId && $0.companionPaired }) else {
            return
        }
        await connect(device: device)
    }

    // MARK: - Pairing & Unpairing (1-PIN Companion → AirPlay Reuse!)

    func startPairing(device: AppleTVDevice, target: PairingTarget = .companion) async {
        errorMessage = nil
        pairingDevice = device
        pairingTarget = target
        isPairingInProgress = true

        do {
            switch target {
            case .companion:
                let client = CompanionClient(host: device.address, port: device.companionPort)
                try await client.startPairing()
                pairingCompanionClient = client
            case .airplay:
                let client = AirPlayMRPClient(host: device.address, port: device.airplayPort)
                try await client.startPairing()
                pairingAirPlayClient = client
            }
        } catch {
            errorMessage = error.localizedDescription
            isPairingInProgress = false
            pairingDevice = nil
        }
    }

    func finishPairing(pin: String) async {
        guard let device = pairingDevice else { return }
        isSubmittingPin = true
        errorMessage = nil
        defer { isSubmittingPin = false }

        do {
            switch pairingTarget {
            case .companion:
                guard let client = pairingCompanionClient else { return }
                let creds = try await client.finishPairing(pin: pin)
                pairingCompanionClient = nil
                var stored = credentialsByDeviceId[device.id] ?? StoredDeviceCredentials()
                stored.companion = creds
                credentialsByDeviceId[device.id] = stored
                saveCredentials()
                refreshDeviceFlags()

                isPairingInProgress = false
                pairingDevice = nil
                statusMessage = "Paired with \(device.name)"
                // Connect immediately — connect() automatically tries reusing Companion credentials for AirPlay!
                await connect(device: device)

            case .airplay:
                guard let client = pairingAirPlayClient else { return }
                let creds = try await client.finishPairing(pin: pin)
                pairingAirPlayClient = nil
                var stored = credentialsByDeviceId[device.id] ?? StoredDeviceCredentials()
                stored.airplay = creds
                credentialsByDeviceId[device.id] = stored
                saveCredentials()
                refreshDeviceFlags()

                isPairingInProgress = false
                pairingDevice = nil
                statusMessage = "Paired AirPlay with \(device.name)"
                await connect(device: device)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func skipOrCancelPairing() {
        let comp = pairingCompanionClient
        let ap = pairingAirPlayClient
        pairingCompanionClient = nil
        pairingAirPlayClient = nil
        Task {
            await comp?.disconnect()
            await ap?.disconnect()
        }
        isPairingInProgress = false
        pairingDevice = nil
    }

    func unpair(device: AppleTVDevice) async {
        if connectedDevice?.id == device.id {
            await disconnect()
        }
        credentialsByDeviceId.removeValue(forKey: device.id)
        saveCredentials()
        refreshDeviceFlags()
        statusMessage = "Unpaired \(device.name)"
    }

    private func refreshDeviceFlags() {
        devices = devices.map { dev in
            var copy = dev
            let stored = credentialsByDeviceId[dev.id]
            copy.companionPaired = stored?.companion != nil
            copy.airplayPaired = stored?.airplay != nil
            copy.connected = connectedDevice?.id == dev.id
            return copy
        }
    }

    // MARK: - Connect / Auto-Reconnect / Disconnect

    func connect(device: AppleTVDevice) async {
        errorMessage = nil
        guard let stored = credentialsByDeviceId[device.id],
              let compCreds = stored.companion else {
            await startPairing(device: device, target: .companion)
            return
        }

        await disconnect()
        isConnecting = true
        defer { isConnecting = false }

        // 1. Connect Companion (primary remote control)
        statusMessage = "Connecting to \(device.name)..."
        let comp = CompanionClient(host: device.address, port: device.companionPort)
        await comp.setDisconnectHandler { [weak self] in
            Task { @MainActor in
                await self?.handleCompanionDropped()
            }
        }
        do {
            try await comp.connect(credentials: compCreds)
            self.companionClient = comp
            self.connectedDevice = device
            UserDefaults.standard.set(device.id, forKey: lastDeviceKey)
            refreshDeviceFlags()
            statusMessage = "Connected to \(device.name)"
        } catch {
            errorMessage = "Companion connect failed: \(error.localizedDescription)"
            return
        }

        // Fetch apps + icons in background
        Task { await fetchApps() }

        // 2. Connect AirPlay/MRP — try explicit AirPlay creds OR reuse Companion creds (1-PIN!)
        await connectAirPlay(device: device, stored: stored, fallbackCompCreds: compCreds)
    }

    func reconnectAirPlay() async {
        guard let device = connectedDevice,
              let stored = credentialsByDeviceId[device.id],
              let compCreds = stored.companion else { return }
        await connectAirPlay(device: device, stored: stored, fallbackCompCreds: compCreds)
    }

    private func connectAirPlay(
        device: AppleTVDevice,
        stored: StoredDeviceCredentials,
        fallbackCompCreds: HAPCredentials
    ) async {
        let apCreds = stored.airplay ?? fallbackCompCreds
        let ap = AirPlayMRPClient(host: device.address, port: device.airplayPort)
        await ap.setNowPlayingHandler { [weak self] info in
            Task { @MainActor in
                self?.nowPlaying = info
            }
        }
        await ap.setKeyboardFocusHandler { [weak self] focused in
            Task { @MainActor in
                self?.isKeyboardFocusedOnTV = focused
            }
        }
        await ap.setDisconnectHandler { [weak self] in
            Task { @MainActor in
                await self?.handleAirPlayDropped()
            }
        }
        do {
            try await ap.connect(credentials: apCreds)
            self.airplayClient = ap
            self.isAirPlayConnected = true
            // Persist reused creds if AirPlay accepted Companion creds directly!
            if stored.airplay == nil {
                var updated = stored
                updated.airplay = fallbackCompCreds
                credentialsByDeviceId[device.id] = updated
                saveCredentials()
                refreshDeviceFlags()
            }
            startNowPlayingTicker()
            statusMessage = "Connected to \(device.name) (Remote + Now Playing)"
        } catch {
            AppLog.airplay.warning("AirPlay/MRP connect failed for \(device.name, privacy: .public): \(error.localizedDescription, privacy: .public)")
            self.isAirPlayConnected = false
            statusMessage = "Connected to \(device.name)"
        }
    }

    private func handleAirPlayDropped() async {
        guard let device = connectedDevice,
              !isReconnectingAirPlay,
              let stored = credentialsByDeviceId[device.id],
              let compCreds = stored.companion else { return }

        isReconnectingAirPlay = true
        defer { isReconnectingAirPlay = false }

        nowPlayingTicker?.cancel()
        nowPlayingTicker = nil
        airplayClient = nil
        isAirPlayConnected = false

        let backoffDelaysNs: [UInt64] = [1_000_000_000, 2_500_000_000, 5_000_000_000]
        for delay in backoffDelaysNs {
            try? await Task.sleep(nanoseconds: delay)
            guard connectedDevice?.id == device.id else { return }
            await connectAirPlay(device: device, stored: stored, fallbackCompCreds: compCreds)
            if isAirPlayConnected {
                AppLog.airplay.info("Reconnected AirPlay/MRP to \(device.name, privacy: .public)")
                return
            }
        }
    }

    private func handleCompanionDropped() async {
        guard let device = connectedDevice,
              !isReconnectingCompanion,
              let compCreds = credentialsByDeviceId[device.id]?.companion else { return }

        isReconnectingCompanion = true
        defer { isReconnectingCompanion = false }

        statusMessage = "Reconnecting to \(device.name)..."
        try? await Task.sleep(nanoseconds: 600_000_000)

        guard connectedDevice?.id == device.id else { return }
        let comp = CompanionClient(host: device.address, port: device.companionPort)
        await comp.setDisconnectHandler { [weak self] in
            Task { @MainActor in
                await self?.handleCompanionDropped()
            }
        }
        do {
            try await comp.connect(credentials: compCreds)
            self.companionClient = comp
            statusMessage = "Connected to \(device.name)"
        } catch {
            statusMessage = "Connection interrupted — tap a button to retry"
        }
    }

    func disconnect() async {
        nowPlayingTicker?.cancel()
        nowPlayingTicker = nil
        await companionClient?.disconnect()
        await airplayClient?.disconnect()
        companionClient = nil
        airplayClient = nil
        connectedDevice = nil
        isAirPlayConnected = false
        isKeyboardFocusedOnTV = false
        nowPlaying = nil
        apps = []
        refreshDeviceFlags()
        statusMessage = "Disconnected"
    }

    private func startNowPlayingTicker() {
        nowPlayingTicker?.cancel()
        nowPlayingTicker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, let ap = self.airplayClient else { break }
                let snapshot = await ap.buildNowPlayingSnapshot()
                await MainActor.run {
                    self.nowPlaying = snapshot
                }
            }
        }
    }

    // MARK: - Remote Commands & Press-and-Hold

    private func ensureCompanionConnected() async -> CompanionClient? {
        if let comp = companionClient, await comp.isConnected {
            return comp
        }
        if let device = connectedDevice,
           let compCreds = credentialsByDeviceId[device.id]?.companion {
            let comp = CompanionClient(host: device.address, port: device.companionPort)
            await comp.setDisconnectHandler { [weak self] in
                Task { @MainActor in await self?.handleCompanionDropped() }
            }
            if (try? await comp.connect(credentials: compCreds)) != nil {
                self.companionClient = comp
                return comp
            }
        }
        return nil
    }

    func sendButtonDown(_ command: CompanionHidCommand) {
        let prev = lastHidTask
        lastHidTask = Task {
            _ = await prev?.value
            guard let comp = await ensureCompanionConnected() else { return }
            self.buttonDownTimestamps[command] = DispatchTime.now().uptimeNanoseconds
            try? await comp.sendButtonDown(command)
        }
    }

    func sendButtonUp(_ command: CompanionHidCommand) {
        let prev = lastHidTask
        lastHidTask = Task {
            _ = await prev?.value
            if let downNs = self.buttonDownTimestamps.removeValue(forKey: command) {
                let elapsed = DispatchTime.now().uptimeNanoseconds &- downNs
                let minPressNs: UInt64 = 40_000_000
                if elapsed < minPressNs {
                    try? await Task.sleep(nanoseconds: minPressNs - elapsed)
                }
            }
            guard let comp = await ensureCompanionConnected() else { return }
            try? await comp.sendButtonUp(command)
        }
    }

    func sendCommand(_ action: String) {
        errorMessage = nil
        Task {
            guard let comp = await ensureCompanionConnected() else {
                errorMessage = "Not connected to an Apple TV."
                return
            }
            do {
                switch action {
                case "up": try await comp.pressButton(.up)
                case "down": try await comp.pressButton(.down)
                case "left": try await comp.pressButton(.left)
                case "right": try await comp.pressButton(.right)
                case "select": try await comp.pressButton(.select)
                case "menu": try await comp.pressButton(.menu)
                case "home": try await comp.pressButton(.home)
                case "home_hold": try await comp.pressButton(.home, hold: true)
                case "play_pause": try await comp.pressButton(.playPause)
                case "volume_up": try await comp.pressButton(.volumeUp)
                case "volume_down": try await comp.pressButton(.volumeDown)
                case "turn_on":
                    try await comp.pressButton(.wake)
                    statusMessage = "Waking \(connectedDevice?.name ?? "Apple TV")..."
                case "turn_off":
                    try await comp.pressButton(.sleep)
                    statusMessage = "Sleeping \(connectedDevice?.name ?? "Apple TV")..."
                case "skip_forward":
                    try await comp.sendMediaControl(.skipBy, args: ["_skpS": .double(10.0)])
                case "skip_backward":
                    try await comp.sendMediaControl(.skipBy, args: ["_skpS": .double(-10.0)])
                case "next": try await comp.sendMediaControl(.nextTrack)
                case "previous": try await comp.sendMediaControl(.previousTrack)
                default: break
                }
            } catch {
                errorMessage = "Command failed: \(error.localizedDescription)"
            }
        }
    }

    func toggleMute() {
        Task {
            guard let ap = airplayClient else {
                errorMessage = "Mute requires AirPlay/Now Playing connection."
                return
            }
            await ap.toggleMute()
        }
    }

    // MARK: - 60Hz Continuous Touchpad Streaming + Inertia

    func touchBegan() {
        touchSeqID &+= 1
        touchActive = true
        touchLastTranslation = .zero
        touchVirtualX = 500
        touchVirtualY = 500
        touchLastSendTime = 0
        Task {
            guard let comp = await ensureCompanionConnected() else { return }
            try? await comp.sendTouch(x: 500, y: 500, phase: .press)
        }
    }

    func touchMoved(translation: CGPoint, surfaceSize: CGSize) {
        guard touchActive else { return }
        let now = ProcessInfo.processInfo.systemUptime
        guard now - touchLastSendTime >= (1.0 / 60.0) else { return }
        touchLastSendTime = now

        let dx = translation.x - touchLastTranslation.x
        let dy = translation.y - touchLastTranslation.y
        touchLastTranslation = translation

        let w = max(surfaceSize.width, 160)
        let h = max(surfaceSize.height, 160)
        touchVirtualX = max(0, min(1000, touchVirtualX + Double(dx * 1000 / w)))
        touchVirtualY = max(0, min(1000, touchVirtualY + Double(dy * 1000 / h)))

        let x = Int(touchVirtualX.rounded())
        let y = Int(touchVirtualY.rounded())
        Task {
            guard let comp = companionClient else { return }
            try? await comp.sendTouch(x: x, y: y, phase: .hold)
        }
    }

    func touchEnded(translation: CGPoint, velocity: CGPoint, surfaceSize: CGSize) {
        guard touchActive else { return }
        touchMoved(translation: translation, surfaceSize: surfaceSize)
        touchActive = false

        let speed = hypot(velocity.x, velocity.y)
        let seq = touchSeqID
        let w = max(surfaceSize.width, 160)
        let h = max(surfaceSize.height, 160)

        if speed < 140 {
            let x = Int(touchVirtualX.rounded())
            let y = Int(touchVirtualY.rounded())
            Task {
                try? await companionClient?.sendTouch(x: x, y: y, phase: .release)
            }
            return
        }

        // Velocity-based inertia projection (8 eased steps @ 60Hz)
        let projX = max(-w * 0.85, min(w * 0.85, velocity.x * 0.075))
        let projY = max(-h * 0.85, min(h * 0.85, velocity.y * 0.075))
        let startX = touchVirtualX
        let startY = touchVirtualY
        let targetDeltaX = Double(projX * 1000 / w)
        let targetDeltaY = Double(projY * 1000 / h)

        Task {
            let steps = 8
            var lastX = Int(startX.rounded())
            var lastY = Int(startY.rounded())
            for step in 1...steps {
                guard self.touchSeqID == seq else { return }
                try? await Task.sleep(nanoseconds: 16_000_000)
                let p = Double(step) / Double(steps)
                let eased = 1.0 - (1.0 - p) * (1.0 - p)
                lastX = max(0, min(1000, Int((startX + targetDeltaX * eased).rounded())))
                lastY = max(0, min(1000, Int((startY + targetDeltaY * eased).rounded())))
                try? await companionClient?.sendTouch(x: lastX, y: lastY, phase: .hold)
            }
            guard self.touchSeqID == seq else { return }
            try? await companionClient?.sendTouch(x: lastX, y: lastY, phase: .release)
        }
    }

    // MARK: - Trackpad Two-Finger Hover Scroll -> Siri Remote Touch

    func handleClickpadScroll(_ event: NSEvent) -> Bool {
        // Ignore macOS post-lift momentum so lifting fingers cleanly hands off to tvOS's own inertia
        if !event.momentumPhase.isEmpty {
            return true
        }

        // Map to physical finger travel direction (matching thumb movement on the physical Siri Remote)
        let sign: Double = event.isDirectionInvertedFromDevice ? 1.0 : -1.0
        let dx = Double(event.scrollingDeltaX) * sign
        let dy = Double(event.scrollingDeltaY) * sign

        // Non-precise (notched) mouse scroll wheel: map cleanly to discrete D-pad steps
        if !event.hasPreciseScrollingDeltas {
            let now = ProcessInfo.processInfo.systemUptime
            guard now - scrollLastDiscreteTime >= 0.08 else { return true }
            if abs(dy) >= abs(dx), abs(dy) > 0.1 {
                scrollLastDiscreteTime = now
                sendCommand(dy > 0 ? "down" : "up")
            } else if abs(dx) > 0.1 {
                scrollLastDiscreteTime = now
                sendCommand(dx > 0 ? "right" : "left")
            }
            return true
        }

        switch event.phase {
        case .began:
            scrollTouchBegan()
            if dx != 0 || dy != 0 {
                scrollTouchMoved(deltaX: dx, deltaY: dy)
            }
        case .changed:
            if !touchActive {
                scrollTouchBegan()
            }
            scrollTouchMoved(deltaX: dx, deltaY: dy)
        case .ended, .cancelled:
            if touchActive {
                if dx != 0 || dy != 0 {
                    scrollTouchMoved(deltaX: dx, deltaY: dy)
                }
                scrollTouchEnded()
            }
        default:
            // Fallback for external trackpads that emit precise deltas without phase flags
            guard dx != 0 || dy != 0 else { return true }
            if !touchActive {
                scrollTouchBegan()
            }
            scrollTouchMoved(deltaX: dx, deltaY: dy)
            scheduleScrollIdleEnd()
        }
        return true
    }

    private func scrollTouchBegan() {
        scrollIdleEndTask?.cancel()
        scrollIdleEndTask = nil
        scrollDirty = false
        scrollPendingDX = 0
        scrollPendingDY = 0
        scrollSmoothedDX = 0
        scrollSmoothedDY = 0
        touchBegan()
    }

    private func scrollTouchMoved(deltaX: Double, deltaY: Double) {
        guard touchActive else { return }

        // Accumulate raw deltas between 60Hz ticks so small trackpad movements aren't dropped
        scrollPendingDX += deltaX
        scrollPendingDY += deltaY
        scrollDirty = true

        let now = ProcessInfo.processInfo.systemUptime
        guard now - touchLastSendTime >= (1.0 / 60.0) else { return }
        touchLastSendTime = now

        // Gentle sensitivity + exponential smoothing + per-tick cap keeps scrolling controlled and smooth
        let scale = scrollSpeed.scale
        let smoothing: Double = 0.55
        let maxStep = scrollSpeed.maxStep

        scrollSmoothedDX = scrollSmoothedDX * (1.0 - smoothing) + (scrollPendingDX * scale) * smoothing
        scrollSmoothedDY = scrollSmoothedDY * (1.0 - smoothing) + (scrollPendingDY * scale) * smoothing
        scrollPendingDX = 0
        scrollPendingDY = 0

        let stepX = max(-maxStep, min(maxStep, scrollSmoothedDX))
        let stepY = max(-maxStep, min(maxStep, scrollSmoothedDY))
        scrollDirty = false

        guard abs(stepX) >= 0.25 || abs(stepY) >= 0.25 else { return }

        if abs(stepY) >= abs(stepX) {
            activeScrollDirection = stepY > 0 ? "down" : "up"
        } else {
            activeScrollDirection = stepX > 0 ? "right" : "left"
        }

        let nextX = touchVirtualX + stepX
        let nextY = touchVirtualY + stepY

        // If continuously scrolling past an edge, smoothly re-center the virtual finger
        // so long lists keep scrolling without hitting the 0...1000 boundary.
        let hitEdge = (nextX <= 12 && stepX < 0)
            || (nextX >= 988 && stepX > 0)
            || (nextY <= 12 && stepY < 0)
            || (nextY >= 988 && stepY > 0)

        if hitEdge {
            let edgeX = Int(max(0, min(1000, nextX)).rounded())
            let edgeY = Int(max(0, min(1000, nextY)).rounded())
            touchVirtualX = 500
            touchVirtualY = 500
            scrollSmoothedDX = 0
            scrollSmoothedDY = 0
            Task {
                guard let comp = companionClient else { return }
                try? await comp.sendTouch(x: edgeX, y: edgeY, phase: .release)
                try? await comp.sendTouch(x: 500, y: 500, phase: .press)
            }
            return
        }

        touchVirtualX = max(0, min(1000, nextX))
        touchVirtualY = max(0, min(1000, nextY))

        let x = Int(touchVirtualX.rounded())
        let y = Int(touchVirtualY.rounded())
        Task {
            guard let comp = companionClient else { return }
            try? await comp.sendTouch(x: x, y: y, phase: .hold)
        }
    }

    func scrollTouchEnded() {
        scrollIdleEndTask?.cancel()
        scrollIdleEndTask = nil
        activeScrollDirection = nil
        guard touchActive else { return }
        touchActive = false

        // Flush any small remaining sub-frame delta gently before releasing
        if scrollDirty {
            let scale = scrollSpeed.scale
            let maxStep = scrollSpeed.maxStep
            let stepX = max(-maxStep, min(maxStep, scrollPendingDX * scale))
            let stepY = max(-maxStep, min(maxStep, scrollPendingDY * scale))
            touchVirtualX = max(0, min(1000, touchVirtualX + stepX))
            touchVirtualY = max(0, min(1000, touchVirtualY + stepY))
        }
        let x = Int(touchVirtualX.rounded())
        let y = Int(touchVirtualY.rounded())
        let flushHold = scrollDirty
        scrollDirty = false
        scrollPendingDX = 0
        scrollPendingDY = 0
        scrollSmoothedDX = 0
        scrollSmoothedDY = 0
        Task {
            guard let comp = companionClient else { return }
            if flushHold {
                try? await comp.sendTouch(x: x, y: y, phase: .hold)
            }
            try? await comp.sendTouch(x: x, y: y, phase: .release)
        }
    }

    private func scheduleScrollIdleEnd() {
        scrollIdleEndTask?.cancel()
        scrollIdleEndTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                self?.scrollTouchEnded()
            }
        }
    }

    // MARK: - Live Incremental Keyboard Typing

    func updateLiveText(_ newText: String) {
        Task {
            guard let comp = await ensureCompanionConnected() else { return }
            do {
                try await comp.updateLiveText(newText)
            } catch {
                // Silent if no text field is focused on TV right now
            }
        }
    }

    func resetLiveText() {
        Task { await companionClient?.resetLiveText() }
    }

    func clearRemoteText() {
        Task {
            guard let comp = await ensureCompanionConnected() else { return }
            try? await comp.sendText("", clearPrevious: true)
            await comp.resetLiveText()
            statusMessage = "Cleared text"
        }
    }

    // MARK: - Apps (with Icons & Custom Drag-to-Reorder)

    func fetchApps() async {
        guard let comp = await ensureCompanionConnected(),
              let deviceId = connectedDevice?.id else { return }
        guard let list = try? await comp.fetchApps() else { return }

        // Apply saved custom ordering if any
        if let savedOrder = appOrderByDeviceId[deviceId], !savedOrder.isEmpty {
            let rank = Dictionary(uniqueKeysWithValues: savedOrder.enumerated().map { ($1, $0) })
            apps = list.sorted { a, b in
                let ra = rank[a.id] ?? Int.max
                let rb = rank[b.id] ?? Int.max
                if ra != rb { return ra < rb }
                return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
            }
        } else {
            apps = list
        }
        iconLoader.loadIcons(for: apps)
    }

    func moveApp(fromId: String, toId: String) {
        guard let fromIdx = apps.firstIndex(where: { $0.id == fromId }),
              let toIdx = apps.firstIndex(where: { $0.id == toId }),
              fromIdx != toIdx else { return }
        let moved = apps.remove(at: fromIdx)
        apps.insert(moved, at: toIdx)
        if let deviceId = connectedDevice?.id {
            appOrderByDeviceId[deviceId] = apps.map(\.id)
            saveAppOrder()
        }
    }

    func launchApp(_ app: TVApp) {
        Task {
            guard let comp = await ensureCompanionConnected() else { return }
            do {
                try await comp.launchApp(bundleId: app.id)
                statusMessage = "Launched \(app.name)"
            } catch {
                errorMessage = "Failed to launch \(app.name)"
            }
        }
    }

    func seek(to seconds: Int) {
        guard let ap = airplayClient else { return }
        Task { await ap.seek(to: seconds) }
    }
}
