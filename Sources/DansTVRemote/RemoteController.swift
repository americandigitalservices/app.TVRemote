import Foundation
#if os(macOS)
import AppKit
import ServiceManagement
#else
import UIKit
#endif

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
    case samsungAllow
    case samsungPin
    case fireTVPin
    case fireTVADB
    case lgAccept
    case lgNetCastPin
    case androidTVPin
    case androidTVADB
    case vizioPin
    case sonyPin
    case hisensePin
    case philipsPin
    case panasonicPin
    case sharpLogin

    var requiresPinInput: Bool {
        switch self {
        case .companion, .airplay, .samsungPin, .fireTVPin, .lgNetCastPin, .androidTVPin, .vizioPin, .sonyPin, .hisensePin, .philipsPin, .panasonicPin, .sharpLogin: return true
        case .samsungAllow, .fireTVADB, .lgAccept, .androidTVADB: return false
        }
    }

    var pinPlaceholder: String {
        switch self {
        case .androidTVPin: return "A1B2C3"
        case .lgNetCastPin: return "000000"
        case .sharpLogin: return "admin:password"
        case .sonyPin: return "0000"
        default: return "0000"
        }
    }

    var minPinLength: Int {
        switch self {
        case .androidTVPin, .lgNetCastPin: return 6
        case .sharpLogin: return 1
        default: return 4
        }
    }

    var symbolName: String {
        switch self {
        case .companion: return "appletvremote.gen4.fill"
        case .airplay: return "airplayvideo"
        case .samsungAllow, .samsungPin: return "tv.fill"
        case .fireTVPin, .fireTVADB: return "flame.fill"
        case .lgAccept, .lgNetCastPin: return "sparkles.tv.fill"
        case .androidTVPin, .androidTVADB: return "display"
        case .vizioPin: return "tv.and.mediabox.fill"
        case .sonyPin: return "tv.inset.filled"
        case .hisensePin: return "tv.fill"
        case .philipsPin: return "sparkles.tv"
        case .panasonicPin: return "tv.and.mediabox"
        case .sharpLogin: return "tv.fill"
        }
    }

    var title: String {
        switch self {
        case .companion: return "Pair Apple TV (Remote)"
        case .airplay: return "Pair Now Playing (AirPlay)"
        case .samsungAllow: return "Allow on Samsung TV"
        case .samsungPin: return "Pair Samsung TV (PIN)"
        case .fireTVPin: return "Pair Amazon Fire TV"
        case .fireTVADB: return "Authorize Fire TV (ADB)"
        case .lgAccept: return "Accept on LG webOS TV"
        case .lgNetCastPin: return "Pair LG NetCast TV (PIN)"
        case .androidTVPin: return "Pair Android / Google TV"
        case .androidTVADB: return "Authorize Google TV (ADB)"
        case .vizioPin: return "Pair Vizio SmartCast TV"
        case .sonyPin: return "Pair Sony Bravia TV"
        case .hisensePin: return "Pair Hisense VIDAA TV"
        case .philipsPin: return "Pair Philips TV"
        case .panasonicPin: return "Pair Panasonic VIERA TV"
        case .sharpLogin: return "Sign In to Sharp Aquos TV"
        }
    }

    var subtitle: String {
        switch self {
        case .companion:
            return "Enter the 4-digit PIN shown on your Apple TV."
        case .airplay:
            return "Enter the 4-digit AirPlay PIN shown on your Apple TV for Now Playing artwork & scrub bar."
        case .samsungAllow:
            return "Use your Samsung remote to select \"Allow\" on the TV screen. Your token will be saved automatically."
        case .samsungPin:
            return "Enter the 4-digit PIN displayed on your Samsung TV screen."
        case .fireTVPin:
            return "Enter the 4-digit PIN displayed on your Fire TV screen."
        case .fireTVADB:
            return "Check \"Always allow from this computer\" and select OK on your Fire TV screen."
        case .lgAccept:
            return "Use your LG Magic Remote to click \"Yes\" / \"Accept\" on the TV prompt. Your client key will be saved."
        case .lgNetCastPin:
            return "Enter the 6-digit pairing key displayed on your LG NetCast TV screen."
        case .androidTVPin:
            return "Enter the 6-character hex code (0–9, A–F) shown on your Android / Google TV."
        case .androidTVADB:
            return "Check \"Always allow from this computer\" and select OK on your Google TV screen."
        case .vizioPin:
            return "Enter the 4-digit PIN shown at the top of your Vizio TV screen."
        case .sonyPin:
            return "Enter the 4-digit PIN displayed on your Sony Bravia TV (or your TV's Pre-Shared Key)."
        case .hisensePin:
            return "Enter the 4-digit PIN displayed on your Hisense VIDAA TV screen."
        case .philipsPin:
            return "Enter the 4-digit PIN displayed on your Philips TV screen."
        case .panasonicPin:
            return "Enter the 4-digit PIN displayed on your Panasonic VIERA TV screen."
        case .sharpLogin:
            return "Enter your TV's AQUOS Remote Control credentials as username:password (from Menu → Initial Setup → AQUOS Remote Control)."
        }
    }
}

@MainActor
final class RemoteController: ObservableObject {
    @Published var isScanning = false
    @Published var isConnecting = false
    @Published var devices: [TVDevice] = []
    @Published var deviceGroups: [TVDeviceGroup] = []
    @Published var hiddenDeviceCount: Int = 0
    @Published var connectedDevice: TVDevice?
    private(set) var activeLocalSubnets: Set<String> = Set(DeviceDiscovery.localPrivateSubnetPrefixes())
    @Published var isAirPlayConnected = false
    @Published var nowPlaying: NowPlayingInfo?
    @Published var apps: [TVApp] = []
    @Published var isKeyboardFocusedOnTV = false
    @Published var statusMessage: String?
    @Published var errorMessage: String?
    @Published var localNetworkDenied = false
    @Published var isDemoMode = false
    @Published var linkedAudioDeviceIdByTVId: [String: String] = [:]

    var availableAudioDevices: [TVDevice] {
        devices.filter { $0.platform.isAudioDevice }
    }

    var linkedAudioDeviceForConnectedTV: TVDevice? {
        guard let tv = connectedDevice, !tv.platform.isAudioDevice,
              let audioId = linkedAudioDeviceIdByTVId[tv.id] ?? store.linkedAudioDeviceId(for: tv.id) else {
            return nil
        }
        return devices.first(where: { $0.id == audioId && $0.platform.isAudioDevice })
    }

    func setLinkedAudioDevice(_ audioDeviceId: String?, for tvId: String) {
        store.setLinkedAudioDeviceId(audioDeviceId, for: tvId)
        linkedAudioDeviceIdByTVId = store.linkedAudioDeviceIdByTVId
        if let audioId = audioDeviceId,
           let audio = devices.first(where: { $0.id == audioId }) {
            statusMessage = "Volume routed to \(audio.name)"
        } else {
            statusMessage = "Volume routed to TV"
        }
    }

    static let demoDeviceId = "demo-virtual-tv"
    private var demoVolume = 42
    private var demoMuted = false

    // Pairing sheet state
    @Published var pairingDevice: TVDevice?
    @Published var pairingTarget: PairingTarget = .companion
    @Published var isPairingInProgress = false
    @Published var isSubmittingPin = false

    // Settings state
    #if os(macOS)
    @Published var launchAtLogin: Bool = false
    @Published var globalHotkeyEnabled: Bool = HotkeyManager.shared.isEnabled
    @Published var hardwareMediaKeysEnabled: Bool = HardwareMediaKeyInterceptor.shared.isEnabled
    @Published var isAccessibilityGranted: Bool = HardwareMediaKeyInterceptor.shared.isAccessibilityGranted
    #endif
    @Published var scrollSpeed: ScrollSpeed = ScrollSpeed(
        rawValue: UserDefaults.standard.string(forKey: "clickpadScrollSpeed") ?? ""
    ) ?? .normal
    @Published var activeScrollDirection: String? = nil

    let iconLoader = AppIconLoader()

    // Active platform clients
    private var companionClient: CompanionClient?
    private var airplayClient: AirPlayMRPClient?
    private var samsungClient: SamsungTVClient?
    private var samsungEncryptedClient: SamsungEncryptedClient?
    private var samsungLegacyClient: SamsungLegacyClient?
    private var rokuClient: RokuTVClient?
    private var fireTVClient: FireTVClient?
    private var lgClient: LGTVClient?
    private var lgNetCastClient: LGNetCastClient?
    private var androidTVClient: AndroidTVClient?
    private var vizioClient: VizioTVClient?
    private var sonyClient: SonyBraviaClient?
    private var hisenseClient: HisenseVIDAAClient?
    private var philipsClient: PhilipsTVClient?
    private var panasonicClient: PanasonicVieraClient?
    private var vestelClient: VestelTVClient?
    private var sharpClient: SharpAquosClient?

    // In-progress pairing clients
    private var pairingCompanionClient: CompanionClient?
    private var pairingAirPlayClient: AirPlayMRPClient?
    private var pairingSamsungClient: SamsungTVClient?
    private var pairingSamsungEncryptedClient: SamsungEncryptedClient?
    private var pairingSamsungLegacyClient: SamsungLegacyClient?
    private var pairingFireTVClient: FireTVClient?
    private var pairingLGClient: LGTVClient?
    private var pairingLGNetCastClient: LGNetCastClient?
    private var pairingAndroidTVClient: AndroidTVClient?
    private var pairingVizioClient: VizioTVClient?
    private var pairingSonyClient: SonyBraviaClient?
    private var pairingHisenseClient: HisenseVIDAAClient?
    private var pairingPhilipsClient: PhilipsTVClient?
    private var pairingPanasonicClient: PanasonicVieraClient?
    private var pairingSharpClient: SharpAquosClient?

    private var nowPlayingTicker: Task<Void, Never>?
    private var isReconnectingCompanion = false
    private var isReconnectingAirPlay = false
    private var wakeObserver: NSObjectProtocol?
    private var lastHidTask: Task<Void, Never>?
    private var buttonDownTimestamps: [CompanionHidCommand: UInt64] = [:]

    // Continuous 60Hz touchpad streaming state (Apple TV) & directional accumulator (other TVs)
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
    private var multiTVScrollAccumX: Double = 0
    private var multiTVScrollAccumY: Double = 0
    private var multiTVDragLastStep: CGPoint = .zero
    private var multiTVDragDidStep = false
    private var liveTextLastSent: String = ""

    private let store = CredentialStore()
    private let lastDeviceKey = "lastConnectedDeviceId"

    var currentCapabilities: TVCapabilities {
        if isDemoMode {
            return [.nowPlaying, .scrubbing, .apps, .liveKeyboard, .inputSource, .extendedControls, .numberPad, .colorButtons, .hdmiInputs, .channelControls]
        }
        return connectedDevice?.capabilities ?? []
    }

    init() {
        self.hiddenDeviceCount = store.hiddenDeviceIds.count
        self.linkedAudioDeviceIdByTVId = store.linkedAudioDeviceIdByTVId
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else { return }
        #if os(macOS)
        self.launchAtLogin = (SMAppService.mainApp.status == .enabled)
        #endif
        installWakeObserver()
        if CommandLine.arguments.contains("--demo") {
            Task {
                await connectDemoTV()
            }
            return
        }
        Task {
            await scanDevices()
            await autoConnectLastDeviceIfAvailable()
        }
    }

    func shutdown() {
        if let wakeObserver {
            #if os(macOS)
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            #else
            NotificationCenter.default.removeObserver(wakeObserver)
            #endif
            self.wakeObserver = nil
        }
        nowPlayingTicker?.cancel()
        nowPlayingTicker = nil
        #if os(macOS)
        HotkeyManager.shared.unregister()
        HardwareMediaKeyInterceptor.shared.stop()
        #endif
        let comp = companionClient
        let ap = airplayClient
        let sam = samsungClient
        let samEnc = samsungEncryptedClient
        let samLeg = samsungLegacyClient
        let roku = rokuClient
        let fire = fireTVClient
        let lg = lgClient
        let lgNC = lgNetCastClient
        let andr = androidTVClient
        let his = hisenseClient
        companionClient = nil
        airplayClient = nil
        samsungClient = nil
        samsungEncryptedClient = nil
        samsungLegacyClient = nil
        rokuClient = nil
        fireTVClient = nil
        lgClient = nil
        lgNetCastClient = nil
        androidTVClient = nil
        vizioClient = nil
        sonyClient = nil
        hisenseClient = nil
        philipsClient = nil
        panasonicClient = nil
        vestelClient = nil
        sharpClient = nil
        Task {
            await comp?.disconnect()
            await ap?.disconnect()
            await sam?.disconnect()
            await samEnc?.closePinPage()
            await samEnc?.disconnect()
            await samLeg?.disconnect()
            await roku?.disconnect()
            await fire?.disconnect()
            await lg?.disconnect()
            await lgNC?.disconnect()
            await andr?.disconnect()
            await his?.disconnect()
        }
    }

    // MARK: - Settings

    #if os(macOS)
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
    #endif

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
            store.setAppOrder(apps.map(\.id), for: deviceId)
        }
    }

    #if os(macOS)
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
    #endif

    private func installWakeObserver() {
        #if os(macOS)
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                await self?.handleSystemWake()
            }
        }
        #else
        wakeObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                await self?.handleSystemWake()
            }
        }
        #endif
    }

    private func handleSystemWake() async {
        #if os(iOS)
        if devices.isEmpty && !isScanning {
            await scanDevices()
        }
        #endif
        guard let device = connectedDevice else { return }
        AppLog.app.info("System woke from sleep; verifying connection to \(device.name, privacy: .public)")
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        guard connectedDevice?.id == device.id else { return }
        await connect(device: device)
    }

    // MARK: - Discovery

    func scanDevices(manualHost: String? = nil) async {
        isScanning = true
        errorMessage = nil
        localNetworkDenied = false
        defer { isScanning = false }

        let trimmed = manualHost?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let explicit = trimmed.isEmpty ? [] : [trimmed]

        activeLocalSubnets = Set(DeviceDiscovery.localPrivateSubnetPrefixes())
        if let detectedNet = DeviceDiscovery.currentNetworkDisplayName() {
            for subnet in activeLocalSubnets {
                store.recordDetectedNetworkName(detectedNet, forSubnet: subnet)
            }
        }

        // Fast path: show cached paired TVs immediately, then probe known hosts (<0.2s)
        var combinedFound: [DeviceDiscovery.DiscoveredEndpoint] = []
        if explicit.isEmpty {
            let cachedInitial = store.cachedPairedDevices()
                .filter { !($0.platform == .appleTV && DeviceDiscovery.isExcludedNonAppleTVModel($0.model)) }
                .map { cached in
                    DeviceDiscovery.DiscoveredEndpoint(
                        name: cached.name,
                        host: cached.host,
                        platform: cached.platform,
                        model: cached.model,
                        os: cached.os,
                        deviceId: cached.deviceId,
                        companionPort: cached.companionPort,
                        airplayPort: cached.airplayPort,
                        servicePort: cached.servicePort,
                        macAddress: cached.macAddress,
                        adbAvailable: cached.adbAvailable
                    )
                }
            if !cachedInitial.isEmpty && devices.isEmpty {
                mergeDiscoveredEndpoints(cachedInitial, replaceAll: false)
            }
        }
        if explicit.isEmpty && !store.knownHosts.isEmpty {
            let quickFound = await DeviceDiscovery.scan(knownHosts: [], explicitHosts: store.knownHosts)
                .filter { !store.isDeviceHidden($0.deviceId) }
            if !quickFound.isEmpty {
                for ep in quickFound {
                    store.rememberDevice(CachedTVDevice(
                        deviceId: ep.deviceId,
                        name: ep.name,
                        host: ep.host,
                        platform: ep.platform,
                        model: ep.model,
                        os: ep.os,
                        companionPort: ep.companionPort,
                        airplayPort: ep.airplayPort,
                        servicePort: ep.servicePort,
                        macAddress: ep.macAddress,
                        adbAvailable: ep.adbAvailable
                    ))
                }
                combinedFound.append(contentsOf: quickFound)
                mergeDiscoveredEndpoints(quickFound, replaceAll: false)
            }
        }

        let scanResult = await DeviceDiscovery.scanDetailed(knownHosts: store.knownHosts, explicitHosts: explicit)
        var found = scanResult.endpoints
        if !explicit.isEmpty {
            for ep in found where store.isDeviceHidden(ep.deviceId) {
                store.unhideDevice(ep.deviceId)
            }
            hiddenDeviceCount = store.hiddenDeviceIds.count
        } else {
            found = found.filter { !store.isDeviceHidden($0.deviceId) }
        }
        for ep in found {
            let existingMac = store.cachedDevicesById[ep.deviceId]?.macAddress
            store.rememberDevice(CachedTVDevice(
                deviceId: ep.deviceId,
                name: ep.name,
                host: ep.host,
                platform: ep.platform,
                model: ep.model,
                os: ep.os,
                companionPort: ep.companionPort,
                airplayPort: ep.airplayPort,
                servicePort: ep.servicePort,
                macAddress: ep.macAddress ?? existingMac,
                adbAvailable: ep.adbAvailable
            ))
        }
        combinedFound.append(contentsOf: found)
        if explicit.isEmpty {
            let liveIds = Set(combinedFound.map(\.deviceId))
            // Auto-clean stale unverified port-5555 ADB cache entries (e.g. PTZ cameras) and AirPlay Macs
            for cached in Array(store.cachedDevicesById.values) where !liveIds.contains(cached.deviceId) {
                let isExcludedApple = cached.platform == .appleTV && DeviceDiscovery.isExcludedNonAppleTVModel(cached.model)
                let cachedSubnet = TVDeviceGroup.subnetKey(forAddress: cached.host)
                let isStaleUnverifiedADB = cached.deviceId.hasPrefix("firetv-adb-")
                    && (store.credentials(for: cached.deviceId) == nil || activeLocalSubnets.contains(cachedSubnet))
                if isExcludedApple || isStaleUnverifiedADB {
                    store.forgetCachedDevice(cached.deviceId)
                    if isStaleUnverifiedADB {
                        store.removeCredentials(for: cached.deviceId)
                    }
                }
            }

            // Preserve previously paired TVs that are currently asleep/powered off under their real brand & name
            for cached in store.cachedPairedDevices() where !liveIds.contains(cached.deviceId) {
                if cached.platform == .appleTV && DeviceDiscovery.isExcludedNonAppleTVModel(cached.model) {
                    continue
                }
                combinedFound.append(DeviceDiscovery.DiscoveredEndpoint(
                    name: cached.name,
                    host: cached.host,
                    platform: cached.platform,
                    model: cached.model,
                    os: cached.os,
                    deviceId: cached.deviceId,
                    companionPort: cached.companionPort,
                    airplayPort: cached.airplayPort,
                    servicePort: cached.servicePort,
                    macAddress: cached.macAddress,
                    adbAvailable: cached.adbAvailable
                ))
            }
        }
        mergeDiscoveredEndpoints(combinedFound, replaceAll: explicit.isEmpty)

        if devices.isEmpty {
            if scanResult.localNetworkDenied {
                localNetworkDenied = true
                errorMessage = "Local Network permission is off in iOS Settings."
                statusMessage = "Local Network access disabled"
            } else {
                statusMessage = trimmed.isEmpty ? "No TVs found on Wi-Fi" : "Could not reach \(trimmed)"
            }
        } else {
            localNetworkDenied = false
            statusMessage = "Found \(devices.count) TV\(devices.count == 1 ? "" : "s")"
        }
    }

    private func mergeDiscoveredEndpoints(_ found: [DeviceDiscovery.DiscoveredEndpoint], replaceAll: Bool) {
        var map: [String: TVDevice] = replaceAll ? [:] : Dictionary(uniqueKeysWithValues: devices.map { ($0.id, $0) })
        for ep in found {
            let stored = store.credentials(for: ep.deviceId)
            let customName = store.customDeviceName(for: ep.deviceId)
            let defaultFireADB = stored?.fireTVUseADB ?? (ep.platform == .fireTV && ep.adbAvailable && stored?.fireTVClientToken == nil && ep.model.contains("ADB"))
            let dev = TVDevice(
                id: ep.deviceId,
                name: customName ?? ep.name,
                discoveredName: ep.name,
                isCustomName: customName != nil,
                address: ep.host,
                platform: ep.platform,
                model: ep.model,
                os: ep.os,
                companionPort: ep.companionPort,
                airplayPort: ep.airplayPort,
                servicePort: ep.servicePort,
                macAddress: ep.macAddress ?? stored?.samsungMac ?? stored?.fireTVMac ?? stored?.lgMac ?? stored?.sonyMac ?? stored?.hisenseMac ?? stored?.philipsMac ?? stored?.panasonicMac ?? stored?.vestelMac,
                companionPaired: stored?.companion != nil,
                airplayPaired: stored?.airplay != nil,
                samsungTokenSaved: ep.servicePort == 8000 ? SamsungEncryptedClient.isEncryptedToken(stored?.samsungToken) : (stored?.samsungToken != nil),
                fireTVTokenSaved: stored?.fireTVClientToken != nil,
                lgClientKeySaved: stored?.lgClientKey != nil,
                androidTVPaired: stored?.androidTVPaired == true,
                vizioTokenSaved: stored?.vizioAuthToken != nil,
                sonyPaired: (stored?.sonyCookie != nil || stored?.sonyPSK != nil),
                hisensePaired: stored?.hisenseClientId != nil,
                philipsPaired: (stored?.philipsUsername != nil && stored?.philipsPassword != nil),
                panasonicPaired: (stored?.panasonicAppId != nil && stored?.panasonicEncKey != nil),
                sharpPaired: stored?.sharpUsername != nil,
                adbAvailable: ep.adbAvailable,
                fireTVUseADB: defaultFireADB,
                connected: connectedDevice?.id == ep.deviceId
            )
            map[dev.id] = dev
        }
        devices = map.values.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        rebuildDeviceGroups()
    }

    func renameDeviceGroup(subnetKey: String, customName: String) {
        let trimmed = customName.trimmingCharacters(in: .whitespacesAndNewlines)
        store.setCustomGroupName(trimmed.isEmpty ? nil : trimmed, forSubnet: subnetKey)
        rebuildDeviceGroups()
        if trimmed.isEmpty {
            statusMessage = "Reset group name to default"
        } else {
            statusMessage = "Renamed group to \(trimmed)"
        }
    }

    func renameDevice(_ device: TVDevice, customName: String) {
        let trimmed = customName.trimmingCharacters(in: .whitespacesAndNewlines)
        store.setCustomDeviceName(trimmed.isEmpty ? nil : trimmed, for: device.id)
        refreshDeviceFlags()
        if trimmed.isEmpty {
            statusMessage = "Reset TV name to \(device.originalName)"
        } else {
            statusMessage = "Renamed TV to \(trimmed)"
        }
    }

    func hideDevice(_ device: TVDevice) async {
        if connectedDevice?.id == device.id {
            await disconnect()
        }
        store.hideDevice(device.id)
        store.forgetCachedDevice(device.id)
        hiddenDeviceCount = store.hiddenDeviceIds.count
        devices.removeAll { $0.id == device.id }
        rebuildDeviceGroups()
        statusMessage = "Hidden \(device.name)"
    }

    func unhideAllDevices() {
        store.unhideAllDevices()
        hiddenDeviceCount = 0
        statusMessage = "Restored hidden devices — rescanning..."
        Task { await scanDevices() }
    }

    private func rebuildDeviceGroups() {
        deviceGroups = TVDeviceGroup.groupDevices(
            devices,
            activeSubnets: activeLocalSubnets,
            customNames: store.groupMetadata.customNames,
            detectedNetworkNames: store.groupMetadata.detectedNetworkNames
        )
    }

    private func autoConnectLastDeviceIfAvailable() async {
        guard connectedDevice == nil,
              let lastId = UserDefaults.standard.string(forKey: lastDeviceKey),
              let device = devices.first(where: { $0.id == lastId && $0.paired }) else {
            return
        }
        await connect(device: device)
    }

    // MARK: - Pairing & Unpairing

    func startPairing(device: TVDevice, target: PairingTarget? = nil) async {
        errorMessage = nil
        let resolvedTarget: PairingTarget
        if let target {
            resolvedTarget = target
        } else {
            switch device.platform {
            case .appleTV: resolvedTarget = .companion
            case .samsung: resolvedTarget = device.servicePort == 8000 ? .samsungPin : .samsungAllow
            case .roku:
                await connect(device: device)
                return
            case .fireTV:
                resolvedTarget = device.fireTVUseADB ? .fireTVADB : .fireTVPin
            case .lg:
                resolvedTarget = device.servicePort == 8080 ? .lgNetCastPin : .lgAccept
            case .androidTV:
                resolvedTarget = device.fireTVUseADB ? .androidTVADB : .androidTVPin
            case .vizio:
                resolvedTarget = .vizioPin
            case .sony:
                resolvedTarget = .sonyPin
            case .hisense:
                resolvedTarget = .hisensePin
            case .philips:
                if device.servicePort == 1925 {
                    await connect(device: device)
                    return
                }
                resolvedTarget = .philipsPin
            case .panasonic:
                if !device.os.contains("PIN") {
                    await connect(device: device)
                    return
                }
                resolvedTarget = .panasonicPin
            case .vestel:
                await connect(device: device)
                return
            case .sharp:
                if !device.os.contains("Login") {
                    await connect(device: device)
                    return
                }
                resolvedTarget = .sharpLogin
            case .denonMarantz, .yamaha, .sonos, .onkyoPioneer, .samsungSoundbar, .lgSoundbar:
                await connect(device: device)
                return
            }
        }

        pairingDevice = device
        pairingTarget = resolvedTarget
        isPairingInProgress = true

        do {
            switch resolvedTarget {
            case .companion:
                let client = CompanionClient(host: device.address, port: device.companionPort)
                try await client.startPairing()
                pairingCompanionClient = client
            case .airplay:
                let client = AirPlayMRPClient(host: device.address, port: device.airplayPort)
                try await client.startPairing()
                pairingAirPlayClient = client
            case .samsungAllow:
                if device.servicePort == 55000 {
                    await pairSamsungLegacyInteractive(device: device)
                } else {
                    await pairSamsungInteractive(device: device)
                }
            case .samsungPin:
                let client = SamsungEncryptedClient(host: device.address)
                try await client.startPairing()
                pairingSamsungEncryptedClient = client
            case .fireTVPin:
                let client = FireTVClient(host: device.address, nativePort: device.servicePort > 0 ? device.servicePort : 8080)
                try await client.startNativePairing()
                pairingFireTVClient = client
            case .fireTVADB:
                await pairFireTVADBInteractive(device: device)
            case .lgAccept:
                await pairLGInteractive(device: device)
            case .lgNetCastPin:
                let client = LGNetCastClient(host: device.address, port: device.servicePort > 0 ? device.servicePort : 8080)
                try await client.startPairing()
                pairingLGNetCastClient = client
            case .androidTVPin:
                let client = AndroidTVClient(host: device.address, remotePort: device.servicePort > 0 ? device.servicePort : 6466)
                try await client.startPairing()
                pairingAndroidTVClient = client
            case .androidTVADB:
                await pairAndroidTVADBInteractive(device: device)
            case .vizioPin:
                let client = VizioTVClient(host: device.address, port: device.servicePort > 0 ? device.servicePort : 7345)
                try await client.startPairing()
                pairingVizioClient = client
            case .sonyPin:
                let client = SonyBraviaClient(host: device.address, port: device.servicePort > 0 ? device.servicePort : 80)
                try await client.startPairing()
                pairingSonyClient = client
            case .hisensePin:
                let client = HisenseVIDAAClient(host: device.address, port: device.servicePort > 0 ? device.servicePort : 36669)
                try await client.startPairing()
                pairingHisenseClient = client
            case .philipsPin:
                let client = PhilipsTVClient(host: device.address, port: device.servicePort > 0 ? device.servicePort : 1926, apiVersion: 6)
                try await client.startPairing()
                pairingPhilipsClient = client
            case .panasonicPin:
                let client = PanasonicVieraClient(host: device.address, port: device.servicePort > 0 ? device.servicePort : 55000)
                try await client.startPairing()
                pairingPanasonicClient = client
            case .sharpLogin:
                pairingSharpClient = SharpAquosClient(host: device.address, port: device.servicePort > 0 ? device.servicePort : 10002)
            }
        } catch {
            errorMessage = error.localizedDescription
            isPairingInProgress = false
            pairingDevice = nil
        }
    }

    private func pairSamsungLegacyInteractive(device: TVDevice) async {
        let client = SamsungLegacyClient(host: device.address, port: device.servicePort > 0 ? device.servicePort : 55000)
        pairingSamsungLegacyClient = client
        do {
            try await client.connect(timeoutSeconds: 25.0)
            guard pairingSamsungLegacyClient != nil else {
                await client.disconnect()
                return
            }
            pairingSamsungLegacyClient = nil
            var stored = store.credentials(for: device.id) ?? StoredDeviceCredentials()
            stored.platform = .samsung
            stored.samsungToken = "legacy55000"
            if let mac = device.macAddress { stored.samsungMac = mac }
            store.setCredentials(stored, for: device.id)

            isPairingInProgress = false
            pairingDevice = nil
            await finalizeSamsungLegacyConnection(client: client, device: device)
        } catch {
            pairingSamsungLegacyClient = nil
            errorMessage = error.localizedDescription
            isPairingInProgress = false
            pairingDevice = nil
        }
    }

    private func pairSamsungInteractive(device: TVDevice) async {
        let port: UInt16 = device.servicePort > 0 ? device.servicePort : 8002
        let useTLS = (port == 8002)
        let client = SamsungTVClient(host: device.address, port: port)
        pairingSamsungClient = client

        do {
            let token = try await client.connect(token: nil, useTLS: useTLS, timeoutSeconds: 30.0)
            guard pairingSamsungClient != nil else {
                await client.disconnect()
                return
            }
            pairingSamsungClient = nil
            var stored = store.credentials(for: device.id) ?? StoredDeviceCredentials()
            stored.platform = .samsung
            stored.samsungToken = token ?? "approved"
            if let mac = device.macAddress { stored.samsungMac = mac }
            store.setCredentials(stored, for: device.id)

            isPairingInProgress = false
            pairingDevice = nil

            await finalizeSamsungConnection(client: client, device: device)
        } catch {
            pairingSamsungClient = nil
            errorMessage = error.localizedDescription
            isPairingInProgress = false
            pairingDevice = nil
        }
    }

    private func pairFireTVADBInteractive(device: TVDevice) async {
        let client = FireTVClient(host: device.address, nativePort: device.servicePort > 0 ? device.servicePort : 8080)
        pairingFireTVClient = client
        do {
            try await client.connectADB()
            guard pairingFireTVClient != nil else {
                await client.disconnect()
                return
            }
            pairingFireTVClient = nil
            var stored = store.credentials(for: device.id) ?? StoredDeviceCredentials()
            stored.platform = .fireTV
            stored.fireTVUseADB = true
            if let mac = device.macAddress { stored.fireTVMac = mac }
            store.setCredentials(stored, for: device.id)

            isPairingInProgress = false
            pairingDevice = nil
            await finalizeFireTVConnection(client: client, device: device, adbMode: true)
        } catch {
            pairingFireTVClient = nil
            errorMessage = error.localizedDescription
            isPairingInProgress = false
            pairingDevice = nil
        }
    }

    private func pairLGInteractive(device: TVDevice) async {
        let client = LGTVClient(host: device.address, port: device.servicePort > 0 ? device.servicePort : 3001)
        pairingLGClient = client
        do {
            let key = try await client.connect(clientKey: nil, timeoutSeconds: 30.0)
            guard pairingLGClient != nil else {
                await client.disconnect()
                return
            }
            pairingLGClient = nil
            var stored = store.credentials(for: device.id) ?? StoredDeviceCredentials()
            stored.platform = .lg
            stored.lgClientKey = key.isEmpty ? "accepted" : key
            if let mac = device.macAddress { stored.lgMac = mac }
            store.setCredentials(stored, for: device.id)

            isPairingInProgress = false
            pairingDevice = nil
            await finalizeLGConnection(client: client, device: device)
        } catch {
            pairingLGClient = nil
            errorMessage = error.localizedDescription
            isPairingInProgress = false
            pairingDevice = nil
        }
    }

    private func pairAndroidTVADBInteractive(device: TVDevice) async {
        let client = AndroidTVClient(host: device.address, remotePort: device.servicePort > 0 ? device.servicePort : 6466)
        pairingAndroidTVClient = client
        do {
            try await client.connectADB()
            guard pairingAndroidTVClient != nil else {
                await client.disconnect()
                return
            }
            pairingAndroidTVClient = nil
            var stored = store.credentials(for: device.id) ?? StoredDeviceCredentials()
            stored.platform = .androidTV
            stored.fireTVUseADB = true
            store.setCredentials(stored, for: device.id)

            isPairingInProgress = false
            pairingDevice = nil
            await finalizeAndroidTVConnection(client: client, device: device, adbMode: true)
        } catch {
            pairingAndroidTVClient = nil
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
                var stored = store.credentials(for: device.id) ?? StoredDeviceCredentials()
                stored.platform = .appleTV
                stored.companion = creds
                store.setCredentials(stored, for: device.id)
                refreshDeviceFlags()

                isPairingInProgress = false
                pairingDevice = nil
                statusMessage = "Paired with \(device.name)"
                await connect(device: device)

            case .airplay:
                guard let client = pairingAirPlayClient else { return }
                let creds = try await client.finishPairing(pin: pin)
                pairingAirPlayClient = nil
                var stored = store.credentials(for: device.id) ?? StoredDeviceCredentials()
                stored.platform = .appleTV
                stored.airplay = creds
                store.setCredentials(stored, for: device.id)
                refreshDeviceFlags()

                isPairingInProgress = false
                pairingDevice = nil
                statusMessage = "Paired AirPlay with \(device.name)"
                await connect(device: device)

            case .fireTVPin:
                guard let client = pairingFireTVClient else { return }
                let token = try await client.finishNativePairing(pin: pin)
                pairingFireTVClient = nil
                var stored = store.credentials(for: device.id) ?? StoredDeviceCredentials()
                stored.platform = .fireTV
                stored.fireTVClientToken = token
                stored.fireTVUseADB = false
                if let mac = device.macAddress { stored.fireTVMac = mac }
                store.setCredentials(stored, for: device.id)
                refreshDeviceFlags()

                isPairingInProgress = false
                pairingDevice = nil
                statusMessage = "Paired with \(device.name)"
                await finalizeFireTVConnection(client: client, device: device, adbMode: false)

            case .androidTVPin:
                guard let client = pairingAndroidTVClient else { return }
                try await client.finishPairing(pin: pin)
                pairingAndroidTVClient = nil
                var stored = store.credentials(for: device.id) ?? StoredDeviceCredentials()
                stored.platform = .androidTV
                stored.androidTVPaired = true
                stored.fireTVUseADB = false
                store.setCredentials(stored, for: device.id)
                refreshDeviceFlags()

                isPairingInProgress = false
                pairingDevice = nil
                statusMessage = "Paired with \(device.name)"
                await connect(device: device)

            case .vizioPin:
                guard let client = pairingVizioClient else { return }
                let token = try await client.finishPairing(pin: pin)
                pairingVizioClient = nil
                var stored = store.credentials(for: device.id) ?? StoredDeviceCredentials()
                stored.platform = .vizio
                stored.vizioAuthToken = token
                store.setCredentials(stored, for: device.id)
                refreshDeviceFlags()

                isPairingInProgress = false
                pairingDevice = nil
                statusMessage = "Paired with \(device.name)"
                await finalizeVizioConnection(client: client, device: device)

            case .sonyPin:
                guard let client = pairingSonyClient else { return }
                let (cookie, psk) = try await client.finishPairing(pin: pin)
                pairingSonyClient = nil
                var stored = store.credentials(for: device.id) ?? StoredDeviceCredentials()
                stored.platform = .sony
                stored.sonyCookie = cookie
                stored.sonyPSK = psk
                if let mac = device.macAddress { stored.sonyMac = mac }
                store.setCredentials(stored, for: device.id)
                refreshDeviceFlags()

                isPairingInProgress = false
                pairingDevice = nil
                statusMessage = "Paired with \(device.name)"
                await finalizeSonyConnection(client: client, device: device)

            case .samsungPin:
                guard let client = pairingSamsungEncryptedClient else { return }
                let (sid, ctxKey) = try await client.finishPairing(pin: pin)
                pairingSamsungEncryptedClient = nil
                var stored = store.credentials(for: device.id) ?? StoredDeviceCredentials()
                stored.platform = .samsung
                stored.samsungToken = SamsungEncryptedClient.encodeStoredCredential(sessionId: sid, ctxKey: ctxKey)
                if let mac = device.macAddress { stored.samsungMac = mac }
                store.setCredentials(stored, for: device.id)
                refreshDeviceFlags()

                isPairingInProgress = false
                pairingDevice = nil
                statusMessage = "Paired with \(device.name)"
                await connect(device: device)

            case .lgNetCastPin:
                guard let client = pairingLGNetCastClient else { return }
                let key = try await client.finishPairing(pin: pin)
                pairingLGNetCastClient = nil
                var stored = store.credentials(for: device.id) ?? StoredDeviceCredentials()
                stored.platform = .lg
                stored.lgClientKey = key
                if let mac = device.macAddress { stored.lgMac = mac }
                store.setCredentials(stored, for: device.id)
                refreshDeviceFlags()

                isPairingInProgress = false
                pairingDevice = nil
                statusMessage = "Paired with \(device.name)"
                await finalizeLGNetCastConnection(client: client, device: device)

            case .hisensePin:
                guard let client = pairingHisenseClient else { return }
                let cid = try await client.finishPairing(pin: pin)
                pairingHisenseClient = nil
                var stored = store.credentials(for: device.id) ?? StoredDeviceCredentials()
                stored.platform = .hisense
                stored.hisenseClientId = cid
                if let mac = device.macAddress { stored.hisenseMac = mac }
                store.setCredentials(stored, for: device.id)
                refreshDeviceFlags()

                isPairingInProgress = false
                pairingDevice = nil
                statusMessage = "Paired with \(device.name)"
                await finalizeHisenseConnection(client: client, device: device)

            case .philipsPin:
                guard let client = pairingPhilipsClient else { return }
                let (user, pass) = try await client.finishPairing(pin: pin)
                pairingPhilipsClient = nil
                var stored = store.credentials(for: device.id) ?? StoredDeviceCredentials()
                stored.platform = .philips
                stored.philipsUsername = user
                stored.philipsPassword = pass
                if let mac = device.macAddress { stored.philipsMac = mac }
                store.setCredentials(stored, for: device.id)
                refreshDeviceFlags()

                isPairingInProgress = false
                pairingDevice = nil
                statusMessage = "Paired with \(device.name)"
                await finalizePhilipsConnection(client: client, device: device)

            case .panasonicPin:
                guard let client = pairingPanasonicClient else { return }
                let (appId, encKey) = try await client.finishPairing(pin: pin)
                pairingPanasonicClient = nil
                var stored = store.credentials(for: device.id) ?? StoredDeviceCredentials()
                stored.platform = .panasonic
                stored.panasonicAppId = appId
                stored.panasonicEncKey = encKey
                if let mac = device.macAddress { stored.panasonicMac = mac }
                store.setCredentials(stored, for: device.id)
                refreshDeviceFlags()

                isPairingInProgress = false
                pairingDevice = nil
                statusMessage = "Paired with \(device.name)"
                await finalizePanasonicConnection(client: client, device: device)

            case .sharpLogin:
                guard let client = pairingSharpClient else { return }
                let (user, pass) = SharpAquosClient.parseCredentialInput(pin)
                try await client.verifyCredentials(username: user, password: pass)
                pairingSharpClient = nil
                var stored = store.credentials(for: device.id) ?? StoredDeviceCredentials()
                stored.platform = .sharp
                stored.sharpUsername = user
                stored.sharpPassword = pass
                store.setCredentials(stored, for: device.id)
                refreshDeviceFlags()

                isPairingInProgress = false
                pairingDevice = nil
                statusMessage = "Signed in to \(device.name)"
                await finalizeSharpConnection(client: client, device: device)

            case .samsungAllow, .fireTVADB, .lgAccept, .androidTVADB:
                break
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func skipOrCancelPairing() {
        let comp = pairingCompanionClient
        let ap = pairingAirPlayClient
        let sam = pairingSamsungClient
        let samEnc = pairingSamsungEncryptedClient
        let samLeg = pairingSamsungLegacyClient
        let fire = pairingFireTVClient
        let lg = pairingLGClient
        let lgNC = pairingLGNetCastClient
        let andr = pairingAndroidTVClient
        let his = pairingHisenseClient
        pairingCompanionClient = nil
        pairingAirPlayClient = nil
        pairingSamsungClient = nil
        pairingSamsungEncryptedClient = nil
        pairingSamsungLegacyClient = nil
        pairingFireTVClient = nil
        pairingLGClient = nil
        pairingLGNetCastClient = nil
        pairingAndroidTVClient = nil
        pairingVizioClient = nil
        pairingSonyClient = nil
        pairingHisenseClient = nil
        pairingPhilipsClient = nil
        pairingPanasonicClient = nil
        pairingSharpClient = nil
        Task {
            await comp?.disconnect()
            await ap?.disconnect()
            await sam?.disconnect()
            await samEnc?.closePinPage()
            await samEnc?.disconnect()
            await samLeg?.disconnect()
            await fire?.disconnect()
            await lg?.disconnect()
            await lgNC?.disconnect()
            await andr?.disconnect()
            await his?.disconnect()
        }
        isPairingInProgress = false
        pairingDevice = nil
    }

    func unpair(device: TVDevice) async {
        if connectedDevice?.id == device.id {
            await disconnect()
        }
        store.removeCredentials(for: device.id)
        refreshDeviceFlags()
        statusMessage = "Unpaired \(device.name)"
    }

    func toggleFireTVADBMode(for device: TVDevice) async {
        guard device.platform == .fireTV || device.platform == .androidTV else { return }
        var stored = store.credentials(for: device.id) ?? StoredDeviceCredentials()
        stored.platform = device.platform
        let nextADB = !(stored.fireTVUseADB ?? device.fireTVUseADB)
        stored.fireTVUseADB = nextADB
        store.setCredentials(stored, for: device.id)
        refreshDeviceFlags()

        if let updated = devices.first(where: { $0.id == device.id }) {
            statusMessage = nextADB ? "Switched \(device.name) to ADB mode" : "Switched \(device.name) to Native PIN mode"
            if connectedDevice?.id == device.id {
                await connect(device: updated)
            }
        }
    }

    private func refreshDeviceFlags() {
        devices = devices.map { dev in
            var copy = dev
            let stored = store.credentials(for: dev.id)
            let original = dev.originalName
            let customName = store.customDeviceName(for: dev.id)
            copy.discoveredName = original
            copy.name = customName ?? original
            copy.isCustomName = (customName != nil)
            copy.companionPaired = stored?.companion != nil
            copy.airplayPaired = stored?.airplay != nil
            copy.samsungTokenSaved = dev.servicePort == 8000 ? SamsungEncryptedClient.isEncryptedToken(stored?.samsungToken) : (stored?.samsungToken != nil)
            copy.fireTVTokenSaved = stored?.fireTVClientToken != nil
            copy.lgClientKeySaved = stored?.lgClientKey != nil
            copy.androidTVPaired = stored?.androidTVPaired == true
            copy.vizioTokenSaved = stored?.vizioAuthToken != nil
            copy.sonyPaired = (stored?.sonyCookie != nil || stored?.sonyPSK != nil)
            copy.hisensePaired = stored?.hisenseClientId != nil
            copy.philipsPaired = (stored?.philipsUsername != nil && stored?.philipsPassword != nil)
            copy.panasonicPaired = (stored?.panasonicAppId != nil && stored?.panasonicEncKey != nil)
            copy.sharpPaired = stored?.sharpUsername != nil
            if let adbPref = stored?.fireTVUseADB {
                copy.fireTVUseADB = adbPref
            }
            if copy.macAddress == nil, let mac = stored?.samsungMac ?? stored?.lgMac ?? stored?.sonyMac {
                copy.macAddress = mac
            }
            copy.connected = connectedDevice?.id == dev.id
            return copy
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        if let activeId = connectedDevice?.id, let refreshed = devices.first(where: { $0.id == activeId }) {
            connectedDevice = refreshed
        }
        rebuildDeviceGroups()
    }

    // MARK: - Connect / Auto-Reconnect / Disconnect

    func connect(device: TVDevice) async {
        errorMessage = nil
        switch device.platform {
        case .appleTV:
            await connectAppleTV(device: device)
        case .samsung:
            await connectSamsung(device: device)
        case .roku:
            await connectRoku(device: device)
        case .fireTV:
            await connectFireTV(device: device)
        case .lg:
            await connectLG(device: device)
        case .androidTV:
            await connectAndroidTV(device: device)
        case .vizio:
            await connectVizio(device: device)
        case .sony:
            await connectSony(device: device)
        case .hisense:
            await connectHisense(device: device)
        case .philips:
            await connectPhilips(device: device)
        case .panasonic:
            await connectPanasonic(device: device)
        case .vestel:
            await connectVestel(device: device)
        case .sharp:
            await connectSharp(device: device)
        case .denonMarantz, .yamaha, .sonos, .onkyoPioneer, .samsungSoundbar, .lgSoundbar:
            await connectAudioDevice(device: device)
        }
    }

    private func connectAudioDevice(device: TVDevice) async {
        await disconnect()
        isConnecting = true
        defer { isConnecting = false }

        var connected = device
        connected.connected = true
        connectedDevice = connected
        UserDefaults.standard.set(device.id, forKey: lastDeviceKey)
        store.rememberDevice(CachedTVDevice(
            deviceId: device.id,
            name: device.originalName,
            host: device.address,
            platform: device.platform,
            model: device.model,
            os: device.os,
            companionPort: 0,
            airplayPort: 0,
            servicePort: device.servicePort,
            macAddress: device.macAddress,
            adbAvailable: false
        ))
        statusMessage = "Connected to \(device.name) (\(device.platform.shortBadge))"
        if device.platform == .sonos {
            let sonos = SonosClient(host: device.address, port: device.servicePort == 0 ? 1400 : device.servicePort, rinconId: device.id)
            nowPlaying = await sonos.fetchNowPlaying()
        }
    }

    private func connectAppleTV(device: TVDevice) async {
        guard let stored = store.credentials(for: device.id),
              let compCreds = stored.companion else {
            await startPairing(device: device, target: .companion)
            return
        }

        await disconnect()
        isConnecting = true
        defer { isConnecting = false }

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

        Task { await fetchApps() }
        await connectAirPlay(device: device, stored: stored, fallbackCompCreds: compCreds)
    }

    private func connectSamsung(device: TVDevice) async {
        let stored = store.credentials(for: device.id)
        if device.servicePort == 55000 {
            guard stored?.samsungToken != nil else {
                await startPairing(device: device, target: .samsungAllow)
                return
            }
            await disconnect()
            isConnecting = true
            defer { isConnecting = false }
            statusMessage = "Connecting to \(device.name)..."
            let client = SamsungLegacyClient(host: device.address, port: 55000)
            do {
                try await client.connect(timeoutSeconds: 15.0)
                await finalizeSamsungLegacyConnection(client: client, device: device)
            } catch {
                errorMessage = error.localizedDescription
            }
            return
        }
        let isLegacyHJ = device.servicePort == 8000 || SamsungEncryptedClient.isEncryptedToken(stored?.samsungToken)
        if isLegacyHJ {
            guard let token = stored?.samsungToken,
                  let decoded = SamsungEncryptedClient.decodeStoredCredential(token) else {
                await startPairing(device: device, target: .samsungPin)
                return
            }
            await disconnect()
            isConnecting = true
            defer { isConnecting = false }

            statusMessage = "Connecting to \(device.name)..."
            let client = SamsungEncryptedClient(host: device.address)
            do {
                try await client.connect(sessionId: decoded.sessionId, ctxKey: decoded.ctxKey)
                await finalizeSamsungEncryptedConnection(client: client, device: device)
            } catch {
                errorMessage = error.localizedDescription
            }
            return
        }

        guard let token = stored?.samsungToken else {
            await startPairing(device: device, target: .samsungAllow)
            return
        }

        await disconnect()
        isConnecting = true
        defer { isConnecting = false }

        statusMessage = "Connecting to \(device.name)..."
        let port: UInt16 = device.servicePort > 0 ? device.servicePort : 8002
        let useTLS = (port == 8002)
        let client = SamsungTVClient(host: device.address, port: port)
        do {
            let newToken = try await client.connect(token: token == "approved" ? nil : token, useTLS: useTLS, timeoutSeconds: 15.0)
            if let newToken, !newToken.isEmpty {
                var updated = stored ?? StoredDeviceCredentials()
                updated.platform = .samsung
                updated.samsungToken = newToken
                if let mac = device.macAddress { updated.samsungMac = mac }
                store.setCredentials(updated, for: device.id)
            }
            await finalizeSamsungConnection(client: client, device: device)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func finalizeSamsungLegacyConnection(client: SamsungLegacyClient, device: TVDevice) async {
        await disconnect()
        self.samsungLegacyClient = client
        self.connectedDevice = device
        UserDefaults.standard.set(device.id, forKey: lastDeviceKey)
        refreshDeviceFlags()
        statusMessage = "Connected to \(device.name)"
        Task { await fetchApps() }
    }

    private func finalizeSamsungEncryptedConnection(client: SamsungEncryptedClient, device: TVDevice) async {
        await disconnect()
        await client.setDisconnectHandler { [weak self] in
            Task { @MainActor in
                guard let self, self.connectedDevice?.id == device.id else { return }
                self.statusMessage = "Samsung TV disconnected — tap a button to reconnect"
            }
        }
        self.samsungEncryptedClient = client
        self.connectedDevice = device
        UserDefaults.standard.set(device.id, forKey: lastDeviceKey)
        refreshDeviceFlags()
        statusMessage = "Connected to \(device.name)"
        Task { await fetchApps() }
    }

    private func finalizeSamsungConnection(client: SamsungTVClient, device: TVDevice) async {
        await disconnect()
        await client.setTokenUpdatedHandler { [weak self] newTok in
            Task { @MainActor in
                guard let self else { return }
                var updated = self.store.credentials(for: device.id) ?? StoredDeviceCredentials()
                updated.platform = .samsung
                updated.samsungToken = newTok
                self.store.setCredentials(updated, for: device.id)
                self.refreshDeviceFlags()
            }
        }
        await client.setDisconnectHandler { [weak self] in
            Task { @MainActor in
                guard let self, self.connectedDevice?.id == device.id else { return }
                self.statusMessage = "Samsung TV disconnected — tap a button to reconnect"
            }
        }
        self.samsungClient = client
        self.connectedDevice = device
        UserDefaults.standard.set(device.id, forKey: lastDeviceKey)
        refreshDeviceFlags()
        statusMessage = "Connected to \(device.name)"
        Task { await fetchApps() }
    }

    private func connectRoku(device: TVDevice) async {
        await disconnect()
        isConnecting = true
        defer { isConnecting = false }

        let port: UInt16 = device.servicePort > 0 ? device.servicePort : 8060
        let client = RokuTVClient(host: device.address, port: port)
        // Authenticate ECP-2 WebSocket upfront (required for Roku OS 14.1+ Limited Mode);
        // if an older Roku doesn't support ECP-2, commands automatically fall back to HTTP ECP.
        try? await client.connect()
        self.rokuClient = client
        self.connectedDevice = device
        var stored = store.credentials(for: device.id) ?? StoredDeviceCredentials()
        if stored.platform != .roku {
            stored.platform = .roku
            store.setCredentials(stored, for: device.id)
        }
        UserDefaults.standard.set(device.id, forKey: lastDeviceKey)
        refreshDeviceFlags()
        statusMessage = "Connected to \(device.name)"

        Task { await fetchApps() }
        startRokuNowPlayingTicker()
    }

    private func connectFireTV(device: TVDevice) async {
        let stored = store.credentials(for: device.id)
        let useADB = stored?.fireTVUseADB ?? device.fireTVUseADB

        if useADB {
            await disconnect()
            isConnecting = true
            defer { isConnecting = false }
            statusMessage = "Connecting to \(device.name) (ADB)..."
            let client = FireTVClient(host: device.address, nativePort: device.servicePort > 0 ? device.servicePort : 8080)
            do {
                try await client.connectADB()
                await finalizeFireTVConnection(client: client, device: device, adbMode: true)
            } catch ADBError.authorizationPending {
                await startPairing(device: device, target: .fireTVADB)
            } catch {
                errorMessage = "Fire TV ADB connect failed: \(error.localizedDescription)"
            }
            return
        }

        guard let token = stored?.fireTVClientToken else {
            await startPairing(device: device, target: .fireTVPin)
            return
        }

        await disconnect()
        let client = FireTVClient(host: device.address, nativePort: device.servicePort > 0 ? device.servicePort : 8080)
        await client.connectNative(clientToken: token)
        await finalizeFireTVConnection(client: client, device: device, adbMode: false)
        // Proactively wake Fire OS 7+ dormant :8080 Lightning remote service via DIAL so the first button tap is instant
        let hostAddress = device.address
        Task.detached(priority: .utility) {
            _ = await FireTVClient.wakeNativeRemoteService(host: hostAddress)
        }
    }

    private func finalizeFireTVConnection(client: FireTVClient, device: TVDevice, adbMode: Bool) async {
        await disconnect()
        self.fireTVClient = client
        var active = device
        active.fireTVUseADB = adbMode
        self.connectedDevice = active
        UserDefaults.standard.set(device.id, forKey: lastDeviceKey)
        refreshDeviceFlags()
        statusMessage = adbMode ? "Connected to \(device.name) (ADB)" : "Connected to \(device.name)"
        Task { await fetchApps() }
        if adbMode {
            startFireTVNowPlayingTicker()
        }
    }

    private func connectLG(device: TVDevice) async {
        let stored = store.credentials(for: device.id)
        if device.servicePort == 8080 {
            guard let key = stored?.lgClientKey else {
                await startPairing(device: device, target: .lgNetCastPin)
                return
            }
            await disconnect()
            isConnecting = true
            defer { isConnecting = false }
            statusMessage = "Connecting to \(device.name)..."
            let client = LGNetCastClient(host: device.address, port: 8080)
            do {
                try await client.connect(pairingKey: key)
                await finalizeLGNetCastConnection(client: client, device: device)
            } catch {
                errorMessage = error.localizedDescription
            }
            return
        }
        guard let key = stored?.lgClientKey else {
            await startPairing(device: device, target: .lgAccept)
            return
        }
        await disconnect()
        isConnecting = true
        defer { isConnecting = false }
        statusMessage = "Connecting to \(device.name)..."
        let client = LGTVClient(host: device.address, port: device.servicePort > 0 ? device.servicePort : 3001)
        do {
            let newKey = try await client.connect(clientKey: key == "accepted" ? nil : key, timeoutSeconds: 15.0)
            if !newKey.isEmpty && newKey != key {
                var updated = stored ?? StoredDeviceCredentials()
                updated.platform = .lg
                updated.lgClientKey = newKey
                if let mac = device.macAddress { updated.lgMac = mac }
                store.setCredentials(updated, for: device.id)
            }
            await finalizeLGConnection(client: client, device: device)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func finalizeLGNetCastConnection(client: LGNetCastClient, device: TVDevice) async {
        await disconnect()
        self.lgNetCastClient = client
        self.connectedDevice = device
        UserDefaults.standard.set(device.id, forKey: lastDeviceKey)
        refreshDeviceFlags()
        statusMessage = "Connected to \(device.name)"
    }

    private func finalizeLGConnection(client: LGTVClient, device: TVDevice) async {
        await disconnect()
        await client.setDisconnectHandler { [weak self] in
            Task { @MainActor in
                guard let self, self.connectedDevice?.id == device.id else { return }
                self.statusMessage = "LG TV disconnected — tap a button to reconnect"
            }
        }
        self.lgClient = client
        self.connectedDevice = device
        UserDefaults.standard.set(device.id, forKey: lastDeviceKey)
        refreshDeviceFlags()
        statusMessage = "Connected to \(device.name)"
        Task { await fetchApps() }
    }

    private func connectAndroidTV(device: TVDevice) async {
        let stored = store.credentials(for: device.id)
        let useADB = stored?.fireTVUseADB ?? device.fireTVUseADB

        if useADB {
            await disconnect()
            isConnecting = true
            defer { isConnecting = false }
            statusMessage = "Connecting to \(device.name) (ADB)..."
            let client = AndroidTVClient(host: device.address, remotePort: device.servicePort > 0 ? device.servicePort : 6466)
            do {
                try await client.connectADB()
                await finalizeAndroidTVConnection(client: client, device: device, adbMode: true)
            } catch ADBError.authorizationPending {
                await startPairing(device: device, target: .androidTVADB)
            } catch {
                errorMessage = "Google TV ADB connect failed: \(error.localizedDescription)"
            }
            return
        }

        guard stored?.androidTVPaired == true else {
            await startPairing(device: device, target: .androidTVPin)
            return
        }
        await disconnect()
        isConnecting = true
        defer { isConnecting = false }
        statusMessage = "Connecting to \(device.name)..."
        let client = AndroidTVClient(host: device.address, remotePort: device.servicePort > 0 ? device.servicePort : 6466)
        do {
            try await client.connectRemote()
            await finalizeAndroidTVConnection(client: client, device: device, adbMode: false)
        } catch {
            errorMessage = "Google TV connect failed: \(error.localizedDescription)"
        }
    }

    private func finalizeAndroidTVConnection(client: AndroidTVClient, device: TVDevice, adbMode: Bool) async {
        await disconnect()
        self.androidTVClient = client
        var active = device
        active.fireTVUseADB = adbMode
        self.connectedDevice = active
        UserDefaults.standard.set(device.id, forKey: lastDeviceKey)
        refreshDeviceFlags()
        statusMessage = adbMode ? "Connected to \(device.name) (ADB)" : "Connected to \(device.name)"
        Task { await fetchApps() }
        if adbMode {
            startAndroidTVNowPlayingTicker()
        }
    }

    private func connectVizio(device: TVDevice) async {
        guard let token = store.credentials(for: device.id)?.vizioAuthToken else {
            await startPairing(device: device, target: .vizioPin)
            return
        }
        let client = VizioTVClient(host: device.address, port: device.servicePort > 0 ? device.servicePort : 7345)
        await client.setAuthToken(token)
        await finalizeVizioConnection(client: client, device: device)
    }

    private func finalizeVizioConnection(client: VizioTVClient, device: TVDevice) async {
        await disconnect()
        self.vizioClient = client
        self.connectedDevice = device
        UserDefaults.standard.set(device.id, forKey: lastDeviceKey)
        refreshDeviceFlags()
        statusMessage = "Connected to \(device.name)"
        Task { await fetchApps() }
    }

    private func connectVestel(device: TVDevice) async {
        await disconnect()
        let port: UInt16 = device.servicePort > 0 ? device.servicePort : 56789
        let client = VestelTVClient(host: device.address, port: port)
        self.vestelClient = client
        self.connectedDevice = device
        if let mac = device.macAddress {
            var stored = store.credentials(for: device.id) ?? StoredDeviceCredentials()
            stored.platform = .vestel
            stored.vestelMac = mac
            store.setCredentials(stored, for: device.id)
        }
        UserDefaults.standard.set(device.id, forKey: lastDeviceKey)
        refreshDeviceFlags()
        statusMessage = "Connected to \(device.name)"
    }

    private func connectSharp(device: TVDevice) async {
        let stored = store.credentials(for: device.id)
        if device.os.contains("Login"), stored?.sharpUsername == nil {
            await startPairing(device: device, target: .sharpLogin)
            return
        }
        let client = SharpAquosClient(host: device.address, port: device.servicePort > 0 ? device.servicePort : 10002)
        await client.configureAuth(username: stored?.sharpUsername, password: stored?.sharpPassword)
        await finalizeSharpConnection(client: client, device: device)
    }

    private func finalizeSharpConnection(client: SharpAquosClient, device: TVDevice) async {
        await disconnect()
        self.sharpClient = client
        self.connectedDevice = device
        UserDefaults.standard.set(device.id, forKey: lastDeviceKey)
        refreshDeviceFlags()
        statusMessage = "Connected to \(device.name)"
    }

    private func connectPanasonic(device: TVDevice) async {
        let stored = store.credentials(for: device.id)
        let needsPin = device.os.contains("PIN")
        if needsPin, (stored?.panasonicAppId == nil || stored?.panasonicEncKey == nil) {
            await startPairing(device: device, target: .panasonicPin)
            return
        }
        let client = PanasonicVieraClient(host: device.address, port: device.servicePort > 0 ? device.servicePort : 55000)
        if let appId = stored?.panasonicAppId, let encKey = stored?.panasonicEncKey {
            await client.configureEncryption(appId: appId, encKeyBase64: encKey)
        }
        await finalizePanasonicConnection(client: client, device: device)
    }

    private func finalizePanasonicConnection(client: PanasonicVieraClient, device: TVDevice) async {
        await disconnect()
        self.panasonicClient = client
        self.connectedDevice = device
        UserDefaults.standard.set(device.id, forKey: lastDeviceKey)
        refreshDeviceFlags()
        statusMessage = "Connected to \(device.name)"
    }

    private func connectPhilips(device: TVDevice) async {
        let port: UInt16 = device.servicePort > 0 ? device.servicePort : 1926
        let stored = store.credentials(for: device.id)
        if port == 1926 {
            guard let user = stored?.philipsUsername, let pass = stored?.philipsPassword else {
                await startPairing(device: device, target: .philipsPin)
                return
            }
            let client = PhilipsTVClient(host: device.address, port: 1926, apiVersion: 6)
            await client.configureCredentials(username: user, password: pass)
            await finalizePhilipsConnection(client: client, device: device)
        } else {
            let apiVer = device.os.localizedCaseInsensitiveContains("v6") ? 6 : 1
            let client = PhilipsTVClient(host: device.address, port: port, apiVersion: apiVer)
            await finalizePhilipsConnection(client: client, device: device)
        }
    }

    private func finalizePhilipsConnection(client: PhilipsTVClient, device: TVDevice) async {
        await disconnect()
        self.philipsClient = client
        self.connectedDevice = device
        UserDefaults.standard.set(device.id, forKey: lastDeviceKey)
        refreshDeviceFlags()
        statusMessage = "Connected to \(device.name)"
        Task { await fetchApps() }
    }

    private func connectHisense(device: TVDevice) async {
        let stored = store.credentials(for: device.id)
        guard let cid = stored?.hisenseClientId else {
            await startPairing(device: device, target: .hisensePin)
            return
        }
        await disconnect()
        isConnecting = true
        defer { isConnecting = false }
        statusMessage = "Connecting to \(device.name)..."
        let client = HisenseVIDAAClient(host: device.address, port: device.servicePort > 0 ? device.servicePort : 36669, clientId: cid)
        do {
            try await client.connect()
            await finalizeHisenseConnection(client: client, device: device)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func finalizeHisenseConnection(client: HisenseVIDAAClient, device: TVDevice) async {
        await disconnect()
        self.hisenseClient = client
        self.connectedDevice = device
        UserDefaults.standard.set(device.id, forKey: lastDeviceKey)
        refreshDeviceFlags()
        statusMessage = "Connected to \(device.name)"
        Task { await fetchApps() }
    }

    private func connectSony(device: TVDevice) async {
        let stored = store.credentials(for: device.id)
        guard stored?.sonyCookie != nil || stored?.sonyPSK != nil else {
            await startPairing(device: device, target: .sonyPin)
            return
        }
        let client = SonyBraviaClient(host: device.address, port: device.servicePort > 0 ? device.servicePort : 80)
        await client.configureAuth(cookie: stored?.sonyCookie, psk: stored?.sonyPSK)
        await finalizeSonyConnection(client: client, device: device)
    }

    private func finalizeSonyConnection(client: SonyBraviaClient, device: TVDevice) async {
        await disconnect()
        self.sonyClient = client
        self.connectedDevice = device
        UserDefaults.standard.set(device.id, forKey: lastDeviceKey)
        refreshDeviceFlags()
        statusMessage = "Connected to \(device.name)"
        Task { await fetchApps() }
    }

    func reconnectAirPlay() async {
        guard let device = connectedDevice,
              device.platform == .appleTV,
              let stored = store.credentials(for: device.id),
              let compCreds = stored.companion else { return }
        await connectAirPlay(device: device, stored: stored, fallbackCompCreds: compCreds)
    }

    private func connectAirPlay(
        device: TVDevice,
        stored: StoredDeviceCredentials,
        fallbackCompCreds: HAPCredentials
    ) async {
        let apCreds = stored.airplay ?? fallbackCompCreds
        let ap = AirPlayMRPClient(host: device.address, port: device.airplayPort)
        await ap.setNowPlayingHandler { [weak self] info in
            Task { @MainActor in
                guard let self, self.airplayClient == nil || self.airplayClient === ap else { return }
                self.nowPlaying = info
            }
        }
        await ap.setKeyboardFocusHandler { [weak self] focused in
            Task { @MainActor in
                guard let self, self.airplayClient == nil || self.airplayClient === ap else { return }
                self.isKeyboardFocusedOnTV = focused
            }
        }
        await ap.setDisconnectHandler { [weak self] in
            Task { @MainActor in
                guard let self, self.airplayClient === ap else { return }
                await self.handleAirPlayDropped()
            }
        }
        do {
            try await ap.connect(credentials: apCreds)
            self.airplayClient = ap
            self.isAirPlayConnected = true
            self.nowPlaying = await ap.buildNowPlayingSnapshot()
            if stored.airplay == nil {
                var updated = stored
                updated.airplay = fallbackCompCreds
                store.setCredentials(updated, for: device.id)
                refreshDeviceFlags()
            }
            startAppleTVNowPlayingTicker()
            statusMessage = "Connected to \(device.name) (Remote + Now Playing)"
        } catch {
            AppLog.airplay.warning("AirPlay/MRP connect failed for \(device.name, privacy: .public): \(error.localizedDescription, privacy: .public)")
            self.isAirPlayConnected = false
            statusMessage = "Connected to \(device.name)"
        }
    }

    private func handleAirPlayDropped() async {
        guard let device = connectedDevice,
              device.platform == .appleTV,
              !isReconnectingAirPlay,
              let stored = store.credentials(for: device.id),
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
              device.platform == .appleTV,
              !isReconnectingCompanion,
              let compCreds = store.credentials(for: device.id)?.companion else { return }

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
        await samsungClient?.disconnect()
        await samsungEncryptedClient?.disconnect()
        await samsungLegacyClient?.disconnect()
        await rokuClient?.disconnect()
        await fireTVClient?.disconnect()
        await lgClient?.disconnect()
        await lgNetCastClient?.disconnect()
        await androidTVClient?.disconnect()
        await hisenseClient?.disconnect()
        companionClient = nil
        airplayClient = nil
        samsungClient = nil
        samsungEncryptedClient = nil
        samsungLegacyClient = nil
        rokuClient = nil
        fireTVClient = nil
        lgClient = nil
        lgNetCastClient = nil
        androidTVClient = nil
        vizioClient = nil
        sonyClient = nil
        hisenseClient = nil
        philipsClient = nil
        panasonicClient = nil
        vestelClient = nil
        sharpClient = nil
        connectedDevice = nil
        isDemoMode = false
        isAirPlayConnected = false
        isKeyboardFocusedOnTV = false
        nowPlaying = nil
        apps = []
        liveTextLastSent = ""
        refreshDeviceFlags()
        statusMessage = "Disconnected"
    }

    // MARK: - Demo TV Mode (Offline / App Review Sandbox Preview)

    func connectDemoTV() async {
        await disconnect()
        errorMessage = nil
        isDemoMode = true
        demoVolume = 42
        demoMuted = false

        let demoDevice = TVDevice(
            id: Self.demoDeviceId,
            name: "Demo Living Room TV",
            address: "127.0.0.1",
            platform: .samsung,
            model: "Universal Demo TV",
            os: "Demo Mode",
            companionPort: 0,
            airplayPort: 0,
            servicePort: 0,
            samsungTokenSaved: true,
            connected: true
        )
        connectedDevice = demoDevice
        isAirPlayConnected = true
        nowPlaying = NowPlayingInfo(
            connected: true,
            title: "Sample 4K Stream",
            artist: "Demo Living Room TV",
            album: nil,
            mediaType: "Video",
            deviceState: "Playing",
            position: 420,
            totalTime: 2880,
            appName: "Apple TV",
            appId: "com.apple.TVWatchList",
            artworkBase64: nil,
            error: nil
        )
        apps = Self.demoAppsList
        iconLoader.loadIcons(for: apps)
        statusMessage = "Demo Mode — simulated TV active"

        nowPlayingTicker?.cancel()
        nowPlayingTicker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, self.isDemoMode, let np = self.nowPlaying else { break }
                if np.deviceState == "Playing", let pos = np.position, let total = np.totalTime {
                    let next = (pos + 1 >= total) ? 0 : pos + 1
                    self.nowPlaying = NowPlayingInfo(
                        connected: true,
                        title: np.title,
                        artist: np.artist,
                        album: np.album,
                        mediaType: np.mediaType,
                        deviceState: np.deviceState,
                        position: next,
                        totalTime: total,
                        appName: np.appName,
                        appId: np.appId,
                        artworkBase64: np.artworkBase64,
                        error: nil
                    )
                }
            }
        }
    }

    private static let demoAppsList: [TVApp] = [
        TVApp(id: "com.apple.TVWatchList", name: "Apple TV"),
        TVApp(id: "com.netflix.Netflix", name: "Netflix"),
        TVApp(id: "com.google.ios.youtube", name: "YouTube"),
        TVApp(id: "com.disney.disneyplus", name: "Disney+"),
        TVApp(id: "com.amazon.aiv.AIVApp", name: "Prime Video"),
        TVApp(id: "com.hulu.plus", name: "Hulu"),
        TVApp(id: "com.plexapp.plex", name: "Plex"),
        TVApp(id: "com.apple.TVMusic", name: "Music"),
        TVApp(id: "com.apple.TVSearch", name: "Search"),
        TVApp(id: "com.apple.TVSettings", name: "Settings"),
    ]

    private func handleDemoCommand(_ action: String) {
        switch action {
        case "play_pause":
            if let np = nowPlaying {
                let nextState = (np.deviceState == "Playing") ? "Paused" : "Playing"
                nowPlaying = NowPlayingInfo(
                    connected: true,
                    title: np.title,
                    artist: np.artist,
                    album: np.album,
                    mediaType: np.mediaType,
                    deviceState: nextState,
                    position: np.position,
                    totalTime: np.totalTime,
                    appName: np.appName,
                    appId: np.appId,
                    artworkBase64: np.artworkBase64,
                    error: nil
                )
                statusMessage = "Demo TV: \(nextState)"
            }
        case "skip_backward":
            if let np = nowPlaying, let pos = np.position {
                seek(to: max(0, pos - 10))
                statusMessage = "Demo TV: Skip Back 10s"
            }
        case "skip_forward":
            if let np = nowPlaying, let pos = np.position {
                let cap = np.totalTime ?? (pos + 10)
                seek(to: min(cap, pos + 10))
                statusMessage = "Demo TV: Skip Forward 10s"
            }
        case "volume_up":
            demoMuted = false
            demoVolume = min(100, demoVolume + 4)
            statusMessage = "Demo TV Volume: \(demoVolume)%"
        case "volume_down":
            demoMuted = false
            demoVolume = max(0, demoVolume - 4)
            statusMessage = "Demo TV Volume: \(demoVolume)%"
        case "mute":
            demoMuted.toggle()
            statusMessage = demoMuted ? "Demo TV: Muted" : "Demo TV: Unmuted (\(demoVolume)%)"
        case "turn_on":
            statusMessage = "Demo TV: Awake"
        case "turn_off":
            statusMessage = "Demo TV: Standby"
        default:
            let label = action.replacingOccurrences(of: "_", with: " ").capitalized
            statusMessage = "Demo TV: \(label)"
        }
    }

    private func startAppleTVNowPlayingTicker() {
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

    private func startRokuNowPlayingTicker() {
        nowPlayingTicker?.cancel()
        nowPlayingTicker = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, let roku = self.rokuClient else { break }
                let snapshot = await roku.fetchNowPlaying()
                await MainActor.run {
                    self.nowPlaying = snapshot
                }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
        }
    }

    private func startFireTVNowPlayingTicker() {
        nowPlayingTicker?.cancel()
        nowPlayingTicker = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, let fire = self.fireTVClient else { break }
                let snapshot = await fire.fetchNowPlaying()
                await MainActor.run {
                    self.nowPlaying = snapshot
                }
                try? await Task.sleep(nanoseconds: 2_500_000_000)
            }
        }
    }

    private func startAndroidTVNowPlayingTicker() {
        nowPlayingTicker?.cancel()
        nowPlayingTicker = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, let andr = self.androidTVClient else { break }
                let snapshot = await andr.fetchNowPlaying()
                await MainActor.run {
                    self.nowPlaying = snapshot
                }
                try? await Task.sleep(nanoseconds: 2_500_000_000)
            }
        }
    }

    // MARK: - Remote Commands & Press-and-Hold

    private func ensureCompanionConnected() async -> CompanionClient? {
        if let comp = companionClient, await comp.isConnected {
            return comp
        }
        if let device = connectedDevice,
           device.platform == .appleTV,
           let compCreds = store.credentials(for: device.id)?.companion {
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

    private func ensureSamsungConnected() async -> SamsungTVClient? {
        if let sam = samsungClient, await sam.isConnected {
            return sam
        }
        if let device = connectedDevice,
           device.platform == .samsung,
           device.servicePort != 8000,
           let token = store.credentials(for: device.id)?.samsungToken,
           !SamsungEncryptedClient.isEncryptedToken(token) {
            let port: UInt16 = device.servicePort > 0 ? device.servicePort : 8002
            let sam = SamsungTVClient(host: device.address, port: port)
            if (try? await sam.connect(token: token == "approved" ? nil : token, useTLS: port == 8002, timeoutSeconds: 8.0)) != nil {
                self.samsungClient = sam
                return sam
            }
        }
        return nil
    }

    private func ensureSamsungEncryptedConnected() async -> SamsungEncryptedClient? {
        if let sam = samsungEncryptedClient, await sam.isConnected {
            return sam
        }
        if let device = connectedDevice,
           device.platform == .samsung,
           let token = store.credentials(for: device.id)?.samsungToken,
           let decoded = SamsungEncryptedClient.decodeStoredCredential(token) {
            let sam = SamsungEncryptedClient(host: device.address)
            if (try? await sam.connect(sessionId: decoded.sessionId, ctxKey: decoded.ctxKey)) != nil {
                self.samsungEncryptedClient = sam
                return sam
            }
        }
        return nil
    }

    private static func mapHidToCommandName(_ command: CompanionHidCommand) -> String? {
        switch command {
        case .up: return "up"
        case .down: return "down"
        case .left: return "left"
        case .right: return "right"
        case .select: return "select"
        case .menu: return "menu"
        case .home: return "home"
        case .playPause: return "play_pause"
        case .volumeUp: return "volume_up"
        case .volumeDown: return "volume_down"
        case .wake: return "turn_on"
        case .sleep: return "turn_off"
        default: return nil
        }
    }

    func sendButtonDown(_ command: CompanionHidCommand) {
        guard let device = connectedDevice else { return }
        if (command == .volumeUp || command == .volumeDown), linkedAudioDeviceForConnectedTV != nil {
            sendCommand(command == .volumeUp ? "volume_up" : "volume_down")
            return
        }
        if device.platform != .appleTV {
            if let action = Self.mapHidToCommandName(command) {
                if device.platform == .roku, let roku = rokuClient {
                    Task { try? await roku.sendKeyDown(action) }
                } else {
                    sendCommand(action)
                }
            }
            return
        }
        let prev = lastHidTask
        lastHidTask = Task {
            _ = await prev?.value
            guard let comp = await ensureCompanionConnected() else { return }
            self.buttonDownTimestamps[command] = DispatchTime.now().uptimeNanoseconds
            try? await comp.sendButtonDown(command)
        }
    }

    func sendButtonUp(_ command: CompanionHidCommand) {
        guard let device = connectedDevice else { return }
        if (command == .volumeUp || command == .volumeDown), linkedAudioDeviceForConnectedTV != nil {
            return
        }
        if device.platform != .appleTV {
            if device.platform == .roku,
               let action = Self.mapHidToCommandName(command),
               let roku = rokuClient {
                Task { try? await roku.sendKeyUp(action) }
            }
            return
        }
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
        PlatformHaptics.tap()
        errorMessage = nil
        guard let device = connectedDevice else {
            errorMessage = "Not connected to a TV."
            return
        }
        if isDemoMode {
            handleDemoCommand(action)
            return
        }

        // Route Volume +/- and Mute to the TV's linked AVR / Soundbar when configured
        if (action == "volume_up" || action == "volume_down" || action == "mute"),
           let linkedAudio = linkedAudioDeviceForConnectedTV {
            Task {
                do {
                    try await AudioDeviceDispatcher.sendCommand(action, to: linkedAudio)
                } catch {
                    errorMessage = "\(linkedAudio.name) audio failed: \(error.localizedDescription)"
                }
            }
            return
        }

        switch device.platform {
        case .appleTV:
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
                    case "search", "siri": try await comp.pressButton(.siri)
                    case "screensaver": try await comp.pressButton(.screensaver)
                    case "play_pause": try await comp.pressButton(.playPause)
                    case "volume_up": try await comp.pressButton(.volumeUp)
                    case "volume_down": try await comp.pressButton(.volumeDown)
                    case "turn_on":
                        try await comp.pressButton(.wake)
                        statusMessage = "Waking \(device.name)..."
                    case "turn_off":
                        try await comp.pressButton(.sleep)
                        statusMessage = "Sleeping \(device.name)..."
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

        case .samsung:
            if action == "turn_on" {
                if let mac = device.macAddress ?? store.credentials(for: device.id)?.samsungMac {
                    SamsungTVClient.sendWakeOnLAN(macAddress: mac, host: device.address)
                    statusMessage = "Sent Wake-on-LAN to \(device.name)"
                }
            }
            Task {
                if device.servicePort == 55000 || samsungLegacyClient != nil {
                    guard let samLeg = samsungLegacyClient else { return }
                    do {
                        try await samLeg.sendCommand(action)
                        if action == "turn_off" { statusMessage = "Powering off \(device.name)..." }
                    } catch {
                        errorMessage = "Samsung command failed: \(error.localizedDescription)"
                    }
                    return
                }
                if device.servicePort == 8000 || samsungEncryptedClient != nil {
                    guard let samEnc = await ensureSamsungEncryptedConnected() else {
                        if action != "turn_on" {
                            errorMessage = "Samsung TV disconnected."
                        }
                        return
                    }
                    do {
                        try await samEnc.sendCommand(action)
                        if action == "turn_off" {
                            statusMessage = "Powering off \(device.name)..."
                        }
                    } catch {
                        errorMessage = "Samsung command failed: \(error.localizedDescription)"
                    }
                    return
                }
                guard let sam = await ensureSamsungConnected() else {
                    if action != "turn_on" {
                        errorMessage = "Samsung TV disconnected."
                    }
                    return
                }
                do {
                    try await sam.sendCommand(action)
                    if action == "turn_off" {
                        statusMessage = "Powering off \(device.name)..."
                    }
                } catch {
                    errorMessage = "Samsung command failed: \(error.localizedDescription)"
                }
            }

        case .roku:
            Task {
                guard let roku = rokuClient else { return }
                do {
                    try await roku.sendCommand(action)
                    if action == "turn_on" { statusMessage = "Waking \(device.name)..." }
                    if action == "turn_off" { statusMessage = "Powering off \(device.name)..." }
                } catch {
                    errorMessage = "Roku command failed: \(error.localizedDescription)"
                }
            }

        case .fireTV:
            if action == "turn_on" {
                let mac = device.macAddress ?? store.credentials(for: device.id)?.fireTVMac
                if let mac {
                    SamsungTVClient.sendWakeOnLAN(macAddress: mac, host: device.address)
                    statusMessage = "Sent Wake-on-LAN to \(device.name)"
                }
                Task {
                    guard let fire = fireTVClient else { return }
                    do {
                        try await fire.sendCommand(action)
                        statusMessage = "Waking \(device.name)..."
                    } catch {
                        if mac == nil {
                            errorMessage = "Fire TV command failed: \(error.localizedDescription)"
                        }
                    }
                }
                return
            }
            Task {
                guard let fire = fireTVClient else { return }
                do {
                    try await fire.sendCommand(action)
                    if action == "turn_off" { statusMessage = "Sleeping \(device.name)..." }
                } catch {
                    errorMessage = "Fire TV command failed: \(error.localizedDescription)"
                }
            }

        case .lg:
            if action == "turn_on" {
                if let mac = device.macAddress ?? store.credentials(for: device.id)?.lgMac {
                    SamsungTVClient.sendWakeOnLAN(macAddress: mac, host: device.address)
                    statusMessage = "Sent Wake-on-LAN to \(device.name)"
                }
                return
            }
            Task {
                if device.servicePort == 8080 || lgNetCastClient != nil {
                    guard let lgNC = lgNetCastClient else { return }
                    do {
                        try await lgNC.sendCommand(action)
                        if action == "turn_off" { statusMessage = "Powering off \(device.name)..." }
                    } catch {
                        errorMessage = "LG NetCast command failed: \(error.localizedDescription)"
                    }
                    return
                }
                guard let lg = lgClient else { return }
                do {
                    try await lg.sendCommand(action)
                    if action == "turn_off" { statusMessage = "Powering off \(device.name)..." }
                } catch {
                    errorMessage = "LG command failed: \(error.localizedDescription)"
                }
            }

        case .androidTV:
            Task {
                guard let andr = androidTVClient else { return }
                do {
                    try await andr.sendCommand(action)
                    if action == "turn_on" { statusMessage = "Waking \(device.name)..." }
                    if action == "turn_off" { statusMessage = "Sleeping \(device.name)..." }
                } catch {
                    errorMessage = "Google TV command failed: \(error.localizedDescription)"
                }
            }

        case .vizio:
            Task {
                guard let vizio = vizioClient else { return }
                do {
                    try await vizio.sendCommand(action)
                    if action == "turn_on" { statusMessage = "Powering on \(device.name)..." }
                    if action == "turn_off" { statusMessage = "Powering off \(device.name)..." }
                } catch {
                    errorMessage = "Vizio command failed: \(error.localizedDescription)"
                }
            }

        case .sony:
            if action == "turn_on" {
                if let mac = device.macAddress ?? store.credentials(for: device.id)?.sonyMac {
                    SamsungTVClient.sendWakeOnLAN(macAddress: mac, host: device.address)
                }
            }
            Task {
                guard let sony = sonyClient else { return }
                do {
                    try await sony.sendCommand(action)
                    if action == "turn_on" { statusMessage = "Powering on \(device.name)..." }
                    if action == "turn_off" { statusMessage = "Powering off \(device.name)..." }
                } catch {
                    errorMessage = "Sony command failed: \(error.localizedDescription)"
                }
            }

        case .hisense:
            if action == "turn_on" {
                if let mac = device.macAddress ?? store.credentials(for: device.id)?.hisenseMac {
                    SamsungTVClient.sendWakeOnLAN(macAddress: mac, host: device.address)
                    statusMessage = "Sent Wake-on-LAN to \(device.name)"
                }
            }
            Task {
                guard let his = hisenseClient else { return }
                do {
                    try await his.sendCommand(action)
                    if action == "turn_off" { statusMessage = "Powering off \(device.name)..." }
                } catch {
                    if action != "turn_on" {
                        errorMessage = "Hisense command failed: \(error.localizedDescription)"
                    }
                }
            }

        case .philips:
            if action == "turn_on" {
                if let mac = device.macAddress ?? store.credentials(for: device.id)?.philipsMac {
                    SamsungTVClient.sendWakeOnLAN(macAddress: mac, host: device.address)
                    statusMessage = "Sent Wake-on-LAN to \(device.name)"
                }
            }
            Task {
                guard let ph = philipsClient else { return }
                do {
                    try await ph.sendCommand(action)
                    if action == "turn_off" { statusMessage = "Powering off \(device.name)..." }
                } catch {
                    if action != "turn_on" {
                        errorMessage = "Philips command failed: \(error.localizedDescription)"
                    }
                }
            }

        case .panasonic:
            if action == "turn_on" {
                if let mac = device.macAddress ?? store.credentials(for: device.id)?.panasonicMac {
                    SamsungTVClient.sendWakeOnLAN(macAddress: mac, host: device.address)
                    statusMessage = "Sent Wake-on-LAN to \(device.name)"
                }
            }
            Task {
                guard let pana = panasonicClient else { return }
                do {
                    try await pana.sendCommand(action)
                    if action == "turn_off" { statusMessage = "Powering off \(device.name)..." }
                } catch {
                    if action != "turn_on" {
                        errorMessage = "Panasonic command failed: \(error.localizedDescription)"
                    }
                }
            }

        case .vestel:
            if action == "turn_on" {
                if let mac = device.macAddress ?? store.credentials(for: device.id)?.vestelMac {
                    SamsungTVClient.sendWakeOnLAN(macAddress: mac, host: device.address)
                    statusMessage = "Sent Wake-on-LAN to \(device.name)"
                }
            }
            Task {
                guard let vestel = vestelClient else { return }
                do {
                    try await vestel.sendCommand(action)
                    if action == "turn_off" { statusMessage = "Powering off \(device.name)..." }
                } catch {
                    if action != "turn_on" {
                        errorMessage = "Vestel command failed: \(error.localizedDescription)"
                    }
                }
            }

        case .sharp:
            Task {
                guard let sharp = sharpClient else { return }
                do {
                    try await sharp.sendCommand(action)
                    if action == "turn_on" { statusMessage = "Powering on \(device.name)..." }
                    if action == "turn_off" { statusMessage = "Powering off \(device.name)..." }
                } catch {
                    errorMessage = "Sharp command failed: \(error.localizedDescription)"
                }
            }

        case .denonMarantz, .yamaha, .sonos, .onkyoPioneer, .samsungSoundbar, .lgSoundbar:
            Task {
                do {
                    try await AudioDeviceDispatcher.sendCommand(action, to: device)
                    if action == "turn_on" { statusMessage = "Powering on \(device.name)..." }
                    if action == "turn_off" { statusMessage = "Powering off \(device.name)..." }
                    if device.platform == .sonos && (action == "play" || action == "pause" || action == "play_pause" || action == "next" || action == "previous") {
                        let sonos = SonosClient(host: device.address, port: device.servicePort == 0 ? 1400 : device.servicePort, rinconId: device.id)
                        nowPlaying = await sonos.fetchNowPlaying()
                    }
                } catch {
                    errorMessage = "\(device.platform.shortBadge) command failed: \(error.localizedDescription)"
                }
            }
        }
    }

    func toggleMute() {
        PlatformHaptics.tap()
        guard let device = connectedDevice else { return }
        if isDemoMode {
            handleDemoCommand("mute")
            return
        }
        if let linkedAudio = linkedAudioDeviceForConnectedTV {
            Task {
                do {
                    try await AudioDeviceDispatcher.sendCommand("mute", to: linkedAudio)
                } catch {
                    errorMessage = "\(linkedAudio.name) mute failed: \(error.localizedDescription)"
                }
            }
            return
        }
        if device.platform != .appleTV {
            sendCommand("mute")
            return
        }
        Task {
            guard let ap = airplayClient else {
                errorMessage = "Mute requires AirPlay/Now Playing connection."
                return
            }
            await ap.toggleMute()
        }
    }

    // MARK: - 60Hz Continuous Touchpad Streaming + Multi-TV Swipe Fallback

    func touchBegan() {
        if connectedDevice?.platform != .appleTV {
            touchActive = true
            multiTVDragLastStep = .zero
            multiTVDragDidStep = false
            return
        }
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
        if connectedDevice?.platform != .appleTV {
            let dx = translation.x - multiTVDragLastStep.x
            let dy = translation.y - multiTVDragLastStep.y
            let threshold: CGFloat = 30
            if abs(dy) >= threshold && abs(dy) >= abs(dx) {
                multiTVDragLastStep = translation
                multiTVDragDidStep = true
                let dir = dy > 0 ? "down" : "up"
                activeScrollDirection = dir
                sendCommand(dir)
            } else if abs(dx) >= threshold {
                multiTVDragLastStep = translation
                multiTVDragDidStep = true
                let dir = dx > 0 ? "right" : "left"
                activeScrollDirection = dir
                sendCommand(dir)
            }
            return
        }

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
        if connectedDevice?.platform != .appleTV {
            if !multiTVDragDidStep {
                let dist = hypot(translation.x, translation.y)
                if dist >= 14 {
                    let dir: String
                    if abs(translation.y) >= abs(translation.x) {
                        dir = translation.y > 0 ? "down" : "up"
                    } else {
                        dir = translation.x > 0 ? "right" : "left"
                    }
                    sendCommand(dir)
                }
            }
            touchActive = false
            multiTVDragDidStep = false
            activeScrollDirection = nil
            return
        }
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

    // MARK: - Trackpad Two-Finger Hover Scroll (macOS)

    #if os(macOS)
    func handleClickpadScroll(_ event: NSEvent) -> Bool {
        if !event.momentumPhase.isEmpty {
            return true
        }

        let sign: Double = event.isDirectionInvertedFromDevice ? 1.0 : -1.0
        let dx = Double(event.scrollingDeltaX) * sign
        let dy = Double(event.scrollingDeltaY) * sign

        // Non-Apple TVs map two-finger scroll cleanly to stepped D-pad commands
        if connectedDevice?.platform != .appleTV {
            if event.phase == .ended || event.phase == .cancelled {
                multiTVScrollAccumX = 0
                multiTVScrollAccumY = 0
                activeScrollDirection = nil
                return true
            }
            let threshold = max(14.0, 32.0 / scrollSpeed.scale)
            multiTVScrollAccumX += dx
            multiTVScrollAccumY += dy
            let now = ProcessInfo.processInfo.systemUptime
            if now - scrollLastDiscreteTime >= 0.09 {
                if abs(multiTVScrollAccumY) >= threshold && abs(multiTVScrollAccumY) >= abs(multiTVScrollAccumX) {
                    let dir = multiTVScrollAccumY > 0 ? "down" : "up"
                    multiTVScrollAccumY = 0
                    multiTVScrollAccumX = 0
                    scrollLastDiscreteTime = now
                    activeScrollDirection = dir
                    sendCommand(dir)
                    scheduleScrollIdleEnd()
                } else if abs(multiTVScrollAccumX) >= threshold {
                    let dir = multiTVScrollAccumX > 0 ? "right" : "left"
                    multiTVScrollAccumX = 0
                    multiTVScrollAccumY = 0
                    scrollLastDiscreteTime = now
                    activeScrollDirection = dir
                    sendCommand(dir)
                    scheduleScrollIdleEnd()
                }
            }
            return true
        }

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

        scrollPendingDX += deltaX
        scrollPendingDY += deltaY
        scrollDirty = true

        let now = ProcessInfo.processInfo.systemUptime
        guard now - touchLastSendTime >= (1.0 / 60.0) else { return }
        touchLastSendTime = now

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
        multiTVScrollAccumX = 0
        multiTVScrollAccumY = 0
        guard touchActive else { return }
        touchActive = false

        guard connectedDevice?.platform == .appleTV else { return }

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
            try? await Task.sleep(nanoseconds: 140_000_000)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                self?.scrollTouchEnded()
            }
        }
    }
    #endif

    // MARK: - Live Incremental Keyboard Typing

    func updateLiveText(_ newText: String) {
        guard let device = connectedDevice else { return }
        if isDemoMode {
            liveTextLastSent = newText
            statusMessage = newText.isEmpty ? "Demo TV: Keyboard ready" : "Demo TV Typing: \(newText)"
            return
        }
        switch device.platform {
        case .appleTV:
            Task {
                guard let comp = await ensureCompanionConnected() else { return }
                do {
                    try await comp.updateLiveText(newText)
                } catch {
                    // Silent if no text field is focused on TV right now
                }
            }
        case .samsung:
            liveTextLastSent = newText
            Task {
                guard let sam = await ensureSamsungConnected() else { return }
                try? await sam.sendText(newText)
            }
        case .roku:
            let prev = liveTextLastSent
            liveTextLastSent = newText
            Task {
                guard let roku = rokuClient else { return }
                if newText.hasPrefix(prev) {
                    let added = String(newText.dropFirst(prev.count))
                    if !added.isEmpty { try? await roku.sendText(added) }
                } else if prev.hasPrefix(newText) {
                    let removedCount = prev.count - newText.count
                    for _ in 0..<removedCount { try? await roku.sendBackspace() }
                } else {
                    for _ in 0..<prev.count { try? await roku.sendBackspace() }
                    if !newText.isEmpty { try? await roku.sendText(newText) }
                }
            }
        case .fireTV:
            let prev = liveTextLastSent
            liveTextLastSent = newText
            Task {
                guard let fire = fireTVClient else { return }
                if newText.hasPrefix(prev) {
                    let added = String(newText.dropFirst(prev.count))
                    if !added.isEmpty { try? await fire.sendText(added) }
                } else if prev.hasPrefix(newText) {
                    let removedCount = prev.count - newText.count
                    for _ in 0..<removedCount { try? await fire.sendBackspace() }
                } else if !newText.isEmpty {
                    try? await fire.sendText(newText)
                }
            }
        case .lg:
            let prev = liveTextLastSent
            liveTextLastSent = newText
            Task {
                guard let lg = lgClient else { return }
                if newText.hasPrefix(prev) {
                    let added = String(newText.dropFirst(prev.count))
                    if !added.isEmpty { try? await lg.sendText(added) }
                } else if prev.hasPrefix(newText) {
                    let removedCount = prev.count - newText.count
                    if removedCount > 0 { try? await lg.sendBackspace(count: removedCount) }
                } else {
                    if !prev.isEmpty { try? await lg.sendBackspace(count: prev.count) }
                    if !newText.isEmpty { try? await lg.sendText(newText) }
                }
            }
        case .androidTV:
            let prev = liveTextLastSent
            liveTextLastSent = newText
            Task {
                guard let andr = androidTVClient else { return }
                if newText.hasPrefix(prev) {
                    let added = String(newText.dropFirst(prev.count))
                    if !added.isEmpty { try? await andr.sendText(added) }
                } else if prev.hasPrefix(newText) {
                    let removedCount = prev.count - newText.count
                    for _ in 0..<removedCount { try? await andr.sendBackspace() }
                }
            }
        case .vizio, .sony, .hisense, .philips, .panasonic, .vestel, .sharp,
             .denonMarantz, .yamaha, .sonos, .onkyoPioneer, .samsungSoundbar, .lgSoundbar:
            liveTextLastSent = newText
        }
    }

    func resetLiveText() {
        liveTextLastSent = ""
        Task { await companionClient?.resetLiveText() }
    }

    func clearRemoteText() {
        guard let device = connectedDevice else { return }
        let prevLen = liveTextLastSent.count
        liveTextLastSent = ""
        if isDemoMode {
            statusMessage = "Demo TV: Cleared text"
            return
        }
        switch device.platform {
        case .appleTV:
            Task {
                guard let comp = await ensureCompanionConnected() else { return }
                try? await comp.sendText("", clearPrevious: true)
                await comp.resetLiveText()
                statusMessage = "Cleared text"
            }
        case .samsung:
            Task {
                guard let sam = await ensureSamsungConnected() else { return }
                try? await sam.sendText("")
                statusMessage = "Cleared text"
            }
        case .roku:
            Task {
                guard let roku = rokuClient else { return }
                for _ in 0..<max(prevLen, 1) { try? await roku.sendBackspace() }
                statusMessage = "Cleared text"
            }
        case .fireTV:
            Task {
                guard let fire = fireTVClient else { return }
                for _ in 0..<max(prevLen, 1) { try? await fire.sendBackspace() }
                statusMessage = "Cleared text"
            }
        case .lg:
            Task {
                guard let lg = lgClient else { return }
                try? await lg.sendBackspace(count: max(prevLen, 1))
                statusMessage = "Cleared text"
            }
        case .androidTV:
            Task {
                guard let andr = androidTVClient else { return }
                for _ in 0..<max(prevLen, 1) { try? await andr.sendBackspace() }
                statusMessage = "Cleared text"
            }
        case .vizio, .sony, .hisense, .philips, .panasonic, .vestel, .sharp,
             .denonMarantz, .yamaha, .sonos, .onkyoPioneer, .samsungSoundbar, .lgSoundbar:
            statusMessage = "Cleared text"
        }
    }

    // MARK: - Apps (with Icons & Custom Drag-to-Reorder)

    func fetchApps() async {
        guard let device = connectedDevice else { return }
        if isDemoMode {
            apps = Self.demoAppsList
            iconLoader.loadIcons(for: apps)
            return
        }
        let list: [TVApp]
        switch device.platform {
        case .appleTV:
            guard let comp = await ensureCompanionConnected(),
                  let fetched = try? await comp.fetchApps() else { return }
            list = fetched
        case .samsung:
            if device.servicePort == 8000 || samsungEncryptedClient != nil {
                list = SamsungEncryptedClient.curatedLegacyApps
            } else {
                guard let sam = await ensureSamsungConnected() else { return }
                list = await sam.fetchApps()
            }
        case .roku:
            guard let roku = rokuClient else { return }
            list = await roku.fetchApps()
        case .fireTV:
            guard let fire = fireTVClient else { return }
            list = await fire.fetchApps()
        case .lg:
            guard let lg = lgClient else { return }
            list = await lg.fetchApps()
        case .androidTV:
            guard let andr = androidTVClient else { return }
            list = await andr.fetchApps()
        case .vizio:
            guard let vizio = vizioClient else { return }
            list = await vizio.fetchApps()
        case .sony:
            guard let sony = sonyClient else { return }
            list = await sony.fetchApps()
        case .hisense:
            list = HisenseVIDAAClient.curatedApps
        case .philips:
            guard let ph = philipsClient else { return }
            list = await ph.fetchApps()
        case .panasonic, .vestel, .sharp,
             .denonMarantz, .yamaha, .sonos, .onkyoPioneer, .samsungSoundbar, .lgSoundbar:
            list = []
        }

        if let savedOrder = store.appOrder(for: device.id), !savedOrder.isEmpty {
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
        if !isDemoMode, let deviceId = connectedDevice?.id {
            store.setAppOrder(apps.map(\.id), for: deviceId)
        }
    }

    func launchApp(_ app: TVApp) {
        guard let device = connectedDevice else { return }
        if isDemoMode {
            nowPlaying = NowPlayingInfo(
                connected: true,
                title: "Watching on \(app.name)",
                artist: "Demo Living Room TV",
                album: nil,
                mediaType: "Video",
                deviceState: "Playing",
                position: 0,
                totalTime: 2400,
                appName: app.name,
                appId: app.id,
                artworkBase64: nil,
                error: nil
            )
            statusMessage = "Demo TV: Launched \(app.name)"
            return
        }
        Task {
            do {
                switch device.platform {
                case .appleTV:
                    guard let comp = await ensureCompanionConnected() else { return }
                    try await comp.launchApp(bundleId: app.id)
                case .samsung:
                    if device.servicePort == 8000 || samsungEncryptedClient != nil {
                        guard let samEnc = await ensureSamsungEncryptedConnected() else { return }
                        try await samEnc.launchApp(appId: app.id)
                    } else {
                        guard let sam = await ensureSamsungConnected() else { return }
                        try await sam.launchApp(appId: app.id)
                    }
                case .roku:
                    guard let roku = rokuClient else { return }
                    try await roku.launchApp(appId: app.id)
                case .fireTV:
                    guard let fire = fireTVClient else { return }
                    try await fire.launchApp(packageName: app.id)
                case .lg:
                    guard let lg = lgClient else { return }
                    try await lg.launchApp(appId: app.id)
                case .androidTV:
                    guard let andr = androidTVClient else { return }
                    try await andr.launchApp(id: app.id)
                case .vizio:
                    guard let vizio = vizioClient else { return }
                    try await vizio.launchApp(id: app.id)
                case .sony:
                    guard let sony = sonyClient else { return }
                    try await sony.launchApp(uri: app.id)
                case .hisense:
                    guard let his = hisenseClient else { return }
                    try await his.launchApp(appId: app.id)
                case .philips:
                    guard let ph = philipsClient else { return }
                    try await ph.launchApp(appId: app.id)
                case .panasonic, .vestel, .sharp,
                     .denonMarantz, .yamaha, .sonos, .onkyoPioneer, .samsungSoundbar, .lgSoundbar:
                    break
                }
                statusMessage = "Launched \(app.name)"
            } catch {
                errorMessage = "Failed to launch \(app.name): \(error.localizedDescription)"
            }
        }
    }

    func seek(to seconds: Int) {
        if isDemoMode, let np = nowPlaying {
            let clamped = max(0, min(np.totalTime ?? seconds, seconds))
            nowPlaying = NowPlayingInfo(
                connected: true,
                title: np.title,
                artist: np.artist,
                album: np.album,
                mediaType: np.mediaType,
                deviceState: np.deviceState,
                position: clamped,
                totalTime: np.totalTime,
                appName: np.appName,
                appId: np.appId,
                artworkBase64: np.artworkBase64,
                error: nil
            )
            return
        }
        guard let ap = airplayClient else { return }
        Task { await ap.seek(to: seconds) }
    }
}
