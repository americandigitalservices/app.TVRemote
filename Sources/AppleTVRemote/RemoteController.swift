import Foundation
import AppKit

enum PairingTarget: Equatable {
    case companion
    case airplay

    var title: String {
        switch self {
        case .companion: return "Pair Remote (Companion)"
        case .airplay: return "Pair Now Playing (AirPlay)"
        }
    }

    var subtitle: String {
        switch self {
        case .companion: return "Enter the 4-digit PIN shown on your TV for remote control, keyboard, and apps."
        case .airplay: return "Enter the 4-digit AirPlay PIN shown on your TV for Now Playing artwork & scrub bar."
        }
    }
}

@MainActor
final class RemoteController: ObservableObject {
    @Published var isScanning = false
    @Published var devices: [AppleTVDevice] = []
    @Published var connectedDevice: AppleTVDevice?
    @Published var isAirPlayConnected = false
    @Published var nowPlaying: NowPlayingInfo?
    @Published var apps: [TVApp] = []
    @Published var statusMessage: String?
    @Published var errorMessage: String?

    // Pairing sheet state
    @Published var pairingDevice: AppleTVDevice?
    @Published var pairingTarget: PairingTarget = .companion
    @Published var isPairingInProgress = false
    @Published var isSubmittingPin = false

    private var companionClient: CompanionClient?
    private var airplayClient: AirPlayMRPClient?
    private var pairingCompanionClient: CompanionClient?
    private var pairingAirPlayClient: AirPlayMRPClient?
    private var nowPlayingTicker: Task<Void, Never>?

    private var credentialsByDeviceId: [String: StoredDeviceCredentials] = [:]
    private var knownHosts: [String] = []

    private let configDir: URL
    private let credsFile: URL
    private let hostsFile: URL

    init() {
        let home = FileManager.default.homeDirectoryForCurrentUser
        self.configDir = home.appendingPathComponent(".config/apple-tv-remote", isDirectory: true)
        self.credsFile = configDir.appendingPathComponent("native_credentials.json")
        self.hostsFile = configDir.appendingPathComponent("known_hosts.json")
        loadPersistence()
        Task { await scanDevices() }
    }

    func shutdown() {
        nowPlayingTicker?.cancel()
        nowPlayingTicker = nil
        let comp = companionClient
        let ap = airplayClient
        companionClient = nil
        airplayClient = nil
        Task {
            await comp?.disconnect()
            await ap?.disconnect()
        }
    }

    // MARK: - Persistence

    private func loadPersistence() {
        if let data = try? Data(contentsOf: credsFile),
           let decoded = try? JSONDecoder().decode([String: StoredDeviceCredentials].self, from: data) {
            credentialsByDeviceId = decoded
        }
        if let data = try? Data(contentsOf: hostsFile),
           let decoded = try? JSONDecoder().decode([String].self, from: data) {
            knownHosts = decoded
        }
    }

    private func saveCredentials() {
        try? FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(credentialsByDeviceId) {
            try? data.write(to: credsFile)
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

        // Merge with existing devices if doing a targeted manual scan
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

    // MARK: - Pairing (Companion + AirPlay)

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

                // If AirPlay isn't paired yet, seamlessly prompt step 2 for Now Playing!
                if stored.airplay == nil {
                    statusMessage = "Remote paired! Now pair AirPlay for Now Playing (or Skip)."
                    await startPairing(device: device, target: .airplay)
                } else {
                    isPairingInProgress = false
                    pairingDevice = nil
                    await connect(device: device)
                }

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
                statusMessage = "Paired Companion + AirPlay with \(device.name)"
                await connect(device: device)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func skipOrCancelPairing() {
        let device = pairingDevice
        let wasAirPlay = pairingTarget == .airplay
        let hasCompanion = device.flatMap { credentialsByDeviceId[$0.id]?.companion } != nil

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

        if wasAirPlay, let device, hasCompanion {
            Task { await connect(device: device) }
        }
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

    // MARK: - Connect / Disconnect

    func connect(device: AppleTVDevice) async {
        errorMessage = nil
        guard let stored = credentialsByDeviceId[device.id],
              let compCreds = stored.companion else {
            await startPairing(device: device, target: .companion)
            return
        }

        await disconnect()

        // 1. Connect Companion (primary remote control)
        statusMessage = "Connecting to \(device.name)..."
        let comp = CompanionClient(host: device.address, port: device.companionPort)
        do {
            try await comp.connect(credentials: compCreds)
            self.companionClient = comp
            self.connectedDevice = device
            refreshDeviceFlags()
            statusMessage = "Connected to \(device.name)"
        } catch {
            errorMessage = "Companion connect failed: \(error.localizedDescription)"
            return
        }

        // Fetch apps in background
        Task { await fetchApps() }

        // 2. Connect AirPlay/MRP (if paired) for live Now Playing + artwork + seek
        if let apCreds = stored.airplay {
            let ap = AirPlayMRPClient(host: device.address, port: device.airplayPort)
            await ap.setNowPlayingHandler { [weak self] info in
                Task { @MainActor in
                    self?.nowPlaying = info
                }
            }
            do {
                try await ap.connect(credentials: apCreds)
                self.airplayClient = ap
                self.isAirPlayConnected = true
                startNowPlayingTicker()
                statusMessage = "Connected to \(device.name) (Remote + Now Playing)"
            } catch {
                // Companion still works even if AirPlay fails
                self.isAirPlayConnected = false
                statusMessage = "Connected to \(device.name) (Now Playing unavailable)"
            }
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

    // MARK: - Remote Actions

    func sendCommand(_ action: String) {
        guard let comp = companionClient else {
            errorMessage = "Not connected to an Apple TV."
            return
        }
        errorMessage = nil
        Task {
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
                case "turn_on": try await comp.pressButton(.wake)
                case "turn_off": try await comp.pressButton(.sleep)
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

    func sendSwipe(direction: String) {
        guard let comp = companionClient else {
            errorMessage = "Not connected to an Apple TV."
            return
        }
        Task {
            do {
                switch direction {
                case "up": try await comp.swipe(startX: 500, startY: 800, endX: 500, endY: 200)
                case "down": try await comp.swipe(startX: 500, startY: 200, endX: 500, endY: 800)
                case "left": try await comp.swipe(startX: 800, startY: 500, endX: 200, endY: 500)
                case "right": try await comp.swipe(startX: 200, startY: 500, endX: 800, endY: 500)
                default: break
                }
            } catch {
                errorMessage = "Swipe failed: \(error.localizedDescription)"
            }
        }
    }

    func sendText(_ text: String, clearPrevious: Bool = true) {
        guard let comp = companionClient else {
            errorMessage = "Not connected to an Apple TV."
            return
        }
        Task {
            do {
                try await comp.sendText(text, clearPrevious: clearPrevious)
                statusMessage = text.isEmpty ? "Cleared text" : "Sent text"
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func fetchApps() async {
        guard let comp = companionClient else { return }
        if let list = try? await comp.fetchApps() {
            apps = list
        }
    }

    func launchApp(_ app: TVApp) {
        guard let comp = companionClient else { return }
        Task {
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
