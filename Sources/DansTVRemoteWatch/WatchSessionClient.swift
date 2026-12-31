import Foundation
import WatchConnectivity
import WatchKit

/// Manages `WCSession` on Apple Watch, caching the last synced snapshot locally for instant launch
/// and dispatching tactile remote commands to the companion iPhone app.
@MainActor
final class WatchSessionClient: NSObject, ObservableObject {
    @Published private(set) var snapshot: WatchRemoteSnapshot = .empty
    @Published private(set) var isPhoneReachable: Bool = false
    @Published private(set) var statusToast: String?
    @Published private(set) var volumeOverlayText: String?

    private static let cacheKey = "watchRemoteCachedSnapshotV1"
    private var toastClearTask: Task<Void, Never>?
    private var volumeClearTask: Task<Void, Never>?

    override init() {
        super.init()
        if let data = UserDefaults.standard.data(forKey: Self.cacheKey),
           let cached = try? JSONDecoder().decode(WatchRemoteSnapshot.self, from: data) {
            self.snapshot = cached
        }
        if WCSession.isSupported() {
            let session = WCSession.default
            session.delegate = self
            session.activate()
        }
    }

    func requestState() {
        send(WatchCommandMessage(kind: .requestState), haptic: nil, silentIfUnreachable: true)
    }

    func requestScan() {
        showToast("Scanning on iPhone...")
        send(WatchCommandMessage(kind: .scan), haptic: .click)
    }

    func sendCommand(_ action: String, haptic: WKHapticType = .click) {
        send(WatchCommandMessage(kind: .command, value: action), haptic: haptic)
        if action == "volume_up" {
            showVolumeOverlay("Vol +")
        } else if action == "volume_down" {
            showVolumeOverlay("Vol −")
        } else if action == "turn_on" {
            showToast("Waking TV...")
        } else if action == "turn_off" {
            showToast("Sleeping TV...")
        }
    }

    func toggleMute() {
        send(WatchCommandMessage(kind: .mute), haptic: .click)
        showVolumeOverlay("Mute")
    }

    func connectDevice(id: String, name: String) {
        showToast("Connecting \(name)...")
        send(WatchCommandMessage(kind: .connect, value: id), haptic: .click)
    }

    func launchApp(id: String, name: String) {
        showToast("Opening \(name)...")
        send(WatchCommandMessage(kind: .launchApp, value: id), haptic: .click)
    }

    private func send(
        _ message: WatchCommandMessage,
        haptic: WKHapticType?,
        silentIfUnreachable: Bool = false
    ) {
        if let haptic {
            WKInterfaceDevice.current().play(haptic)
        }
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated else {
            session.activate()
            return
        }
        guard session.isReachable else {
            isPhoneReachable = false
            if !silentIfUnreachable {
                WKInterfaceDevice.current().play(.failure)
                showToast("Open iPhone app")
            }
            return
        }

        session.sendMessage(
            message.toDictionary(),
            replyHandler: { [weak self] reply in
                if let updated = WatchRemoteSnapshot.from(dictionary: reply) {
                    Task { @MainActor in
                        self?.apply(snapshot: updated)
                    }
                }
            },
            errorHandler: { [weak self] _ in
                Task { @MainActor in
                    if !silentIfUnreachable {
                        self?.showToast("iPhone unreachable")
                    }
                }
            }
        )
    }

    private func apply(snapshot: WatchRemoteSnapshot) {
        self.snapshot = snapshot
        if let data = try? JSONEncoder().encode(snapshot) {
            UserDefaults.standard.set(data, forKey: Self.cacheKey)
        }
    }

    private func showToast(_ text: String) {
        statusToast = text
        toastClearTask?.cancel()
        toastClearTask = Task {
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            guard !Task.isCancelled else { return }
            statusToast = nil
        }
    }

    private func showVolumeOverlay(_ text: String) {
        if let audio = snapshot.linkedAudioName, !audio.isEmpty {
            volumeOverlayText = "\(text) · \(audio)"
        } else {
            volumeOverlayText = text
        }
        volumeClearTask?.cancel()
        volumeClearTask = Task {
            try? await Task.sleep(nanoseconds: 1_100_000_000)
            guard !Task.isCancelled else { return }
            volumeOverlayText = nil
        }
    }
}

extension WatchSessionClient: WCSessionDelegate {
    nonisolated func session(
        _ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState,
        error: Error?
    ) {
        let reachable = session.isReachable
        let existingContext = session.receivedApplicationContext
        Task { @MainActor in
            self.isPhoneReachable = reachable
            if let snap = WatchRemoteSnapshot.from(dictionary: existingContext) {
                self.apply(snapshot: snap)
            }
            if reachable {
                self.requestState()
            }
        }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        let reachable = session.isReachable
        Task { @MainActor in
            self.isPhoneReachable = reachable
            if reachable {
                self.requestState()
            }
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        guard let snap = WatchRemoteSnapshot.from(dictionary: applicationContext) else { return }
        Task { @MainActor in
            self.apply(snapshot: snap)
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        guard let snap = WatchRemoteSnapshot.from(dictionary: message) else { return }
        Task { @MainActor in
            self.apply(snapshot: snap)
        }
    }
}
