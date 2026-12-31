import Combine
import Foundation
import WatchConnectivity

/// Bridges `RemoteController` on iPhone to the companion Apple Watch app via `WatchConnectivity`.
/// All 19 ecosystems (13 TVs + 6 AVR/soundbar brands with linked audio routing) work automatically
/// through the iPhone with zero extra Watch pairing or multicast entitlements.
@MainActor
final class WatchSessionBridge: NSObject, ObservableObject {
    static let shared = WatchSessionBridge()

    private weak var controller: RemoteController?
    private var cancellables = Set<AnyCancellable>()
    private var pendingPushTask: Task<Void, Never>?
    private var lastEncodedData: Data?

    private override init() {
        super.init()
    }

    func attach(to controller: RemoteController) {
        self.controller = controller
        cancellables.removeAll()

        if WCSession.isSupported() {
            let session = WCSession.default
            session.delegate = self
            session.activate()
        }

        // Coalesce controller state changes into compact snapshots for Apple Watch
        let trigger = Publishers.MergeMany(
            controller.$connectedDevice.map { _ in () }.eraseToAnyPublisher(),
            controller.$devices.map { _ in () }.eraseToAnyPublisher(),
            controller.$nowPlaying.map { _ in () }.eraseToAnyPublisher(),
            controller.$apps.map { _ in () }.eraseToAnyPublisher(),
            controller.$isDemoMode.map { _ in () }.eraseToAnyPublisher(),
            controller.$linkedAudioDeviceIdByTVId.map { _ in () }.eraseToAnyPublisher()
        )

        trigger
            .debounce(for: .milliseconds(220), scheduler: DispatchQueue.main)
            .sink { [weak self] in
                self?.pushSnapshot(force: false)
            }
            .store(in: &cancellables)

        pushSnapshot(force: true)
    }

    func buildSnapshot() -> WatchRemoteSnapshot {
        guard let controller else { return .empty }
        let connected = controller.connectedDevice
        let linkedAudio = controller.linkedAudioDeviceForConnectedTV

        let npSummary: WatchNowPlayingSummary? = {
            guard let np = controller.nowPlaying else { return nil }
            let rawState = (np.deviceState ?? "").lowercased()
            let isPlaying = rawState == "playing"
            let isActive = rawState == "active"
            let stateLabel: String = {
                switch rawState {
                case "playing": return "Playing"
                case "paused": return "Paused"
                case "active": return "Active"
                case "loading", "buffering": return "Buffering"
                default: return "Idle"
                }
            }()
            let title = np.title?.trimmingCharacters(in: .whitespacesAndNewlines)
            let effectiveTitle = (title?.isEmpty == false) ? title! : (np.appName ?? "Nothing Playing")
            let subtitle: String? = {
                if let artist = np.artist?.trimmingCharacters(in: .whitespacesAndNewlines), !artist.isEmpty {
                    return artist
                }
                if let appName = np.appName?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !appName.isEmpty,
                   appName.caseInsensitiveCompare(effectiveTitle) != .orderedSame {
                    return appName
                }
                return nil
            }()
            return WatchNowPlayingSummary(
                title: effectiveTitle,
                subtitle: subtitle,
                appName: np.appName,
                stateLabel: stateLabel,
                isPlaying: isPlaying,
                isActive: isActive
            )
        }()

        let deviceSummaries: [WatchDeviceSummary] = controller.devices
            .filter { $0.paired || $0.id == connected?.id }
            .prefix(20)
            .map { dev in
                WatchDeviceSummary(
                    id: dev.id,
                    name: dev.name,
                    platformBadge: dev.platform.shortBadge,
                    symbolName: dev.platform.symbolName,
                    isAudioDevice: dev.platform.isAudioDevice,
                    isConnected: dev.id == connected?.id,
                    isPaired: dev.paired
                )
            }

        let appSummaries: [WatchAppSummary] = controller.apps
            .prefix(24)
            .map { WatchAppSummary(id: $0.id, name: $0.name) }

        return WatchRemoteSnapshot(
            connectedDeviceId: connected?.id,
            connectedDeviceName: connected?.name,
            connectedPlatformBadge: connected?.platform.shortBadge,
            linkedAudioName: linkedAudio?.name,
            isDemoMode: controller.isDemoMode,
            nowPlaying: npSummary,
            devices: deviceSummaries,
            apps: appSummaries,
            updatedAt: Date().timeIntervalSince1970
        )
    }

    func pushSnapshot(force: Bool) {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated, session.isPaired, session.isWatchAppInstalled else {
            return
        }

        let snapshot = buildSnapshot()
        guard let encoded = try? JSONEncoder().encode(snapshot) else { return }
        if !force, encoded == lastEncodedData { return }
        lastEncodedData = encoded

        let dict: [String: Any] = [WatchRemoteSnapshot.payloadKey: encoded]
        try? session.updateApplicationContext(dict)
        if session.isReachable {
            session.sendMessage(dict, replyHandler: nil, errorHandler: nil)
        }
    }

    private func handleIncoming(_ command: WatchCommandMessage) {
        guard let controller else { return }
        switch command.kind {
        case .command:
            guard let action = command.value, !action.isEmpty else { return }
            controller.sendCommand(action)
        case .mute:
            controller.toggleMute()
        case .connect:
            guard let devId = command.value,
                  let target = controller.devices.first(where: { $0.id == devId }) else { return }
            Task {
                await controller.connect(device: target)
                self.pushSnapshot(force: true)
            }
        case .launchApp:
            guard let appId = command.value,
                  let app = controller.apps.first(where: { $0.id == appId }) else { return }
            controller.launchApp(app)
        case .scan:
            Task {
                await controller.scanDevices()
                self.pushSnapshot(force: true)
            }
        case .requestState:
            pushSnapshot(force: true)
        }
    }
}

extension WatchSessionBridge: WCSessionDelegate {
    nonisolated func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: Error?
    ) {
        guard activationState == .activated else { return }
        Task { @MainActor in
            self.pushSnapshot(force: true)
        }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        session.activate()
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        guard session.isReachable else { return }
        Task { @MainActor in
            self.pushSnapshot(force: true)
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        guard let cmd = WatchCommandMessage.from(dictionary: message) else { return }
        Task { @MainActor in
            self.handleIncoming(cmd)
        }
    }

    nonisolated func session(
        _ session: WCSession,
        didReceiveMessage message: [String: Any],
        replyHandler: @escaping ([String: Any]) -> Void
    ) {
        guard let cmd = WatchCommandMessage.from(dictionary: message) else {
            replyHandler([:])
            return
        }
        Task { @MainActor in
            self.handleIncoming(cmd)
            let reply = self.buildSnapshot().toContextDictionary()
            replyHandler(reply)
        }
    }
}
