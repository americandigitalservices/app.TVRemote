#if os(macOS)
import Foundation
import AppKit
import Combine
#if canImport(Sparkle) && !APP_STORE
import Sparkle
#endif

/// Manages automatic and manual macOS app updates via Sparkle 2 backed by GitHub Releases.
/// Excluded from iOS/iPadOS targets and disabled automatically when `APP_STORE` is defined.
@MainActor
final class UpdateController: NSObject, ObservableObject {
    static let shared = UpdateController()

    @Published private(set) var canCheckForUpdates = false
    @Published var automaticallyChecksForUpdates = true

    var isUpdaterAvailable: Bool {
        #if canImport(Sparkle) && !APP_STORE
        return true
        #else
        return false
        #endif
    }

    var currentVersionDisplay: String {
        let short = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        return "Version \(short)"
    }

    #if canImport(Sparkle) && !APP_STORE
    private var updaterController: SPUStandardUpdaterController?
    private var cancellables: Set<AnyCancellable> = []
    #endif

    private override init() {
        super.init()
        #if canImport(Sparkle) && !APP_STORE
        let isTestOrDemo = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || CommandLine.arguments.contains("--demo")
        let controller = SPUStandardUpdaterController(
            startingUpdater: !isTestOrDemo,
            updaterDelegate: nil,
            userDriverDelegate: self
        )
        self.updaterController = controller
        self.canCheckForUpdates = controller.updater.canCheckForUpdates
        self.automaticallyChecksForUpdates = controller.updater.automaticallyChecksForUpdates

        controller.updater.publisher(for: \.canCheckForUpdates)
            .receive(on: RunLoop.main)
            .sink { [weak self] value in
                self?.canCheckForUpdates = value
            }
            .store(in: &cancellables)

        controller.updater.publisher(for: \.automaticallyChecksForUpdates)
            .receive(on: RunLoop.main)
            .sink { [weak self] value in
                if self?.automaticallyChecksForUpdates != value {
                    self?.automaticallyChecksForUpdates = value
                }
            }
            .store(in: &cancellables)
        #endif
    }

    /// Triggers Sparkle's standard interactive update check and brings the menu-bar app forward.
    func checkForUpdates() {
        #if canImport(Sparkle) && !APP_STORE
        NSApp.activate(ignoringOtherApps: true)
        updaterController?.checkForUpdates(nil)
        #endif
    }

    func setAutomaticallyChecksForUpdates(_ enabled: Bool) {
        automaticallyChecksForUpdates = enabled
        #if canImport(Sparkle) && !APP_STORE
        updaterController?.updater.automaticallyChecksForUpdates = enabled
        #endif
    }

    /// Converts a semantic version string (`"1.7.0"`) into a strictly monotonic numeric
    /// `CFBundleVersion` / `sparkle:version` (`"10700"`) so Sparkle reliably detects updates.
    static func numericBuildVersion(from semver: String) -> String {
        let cleaned = semver.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "^v", with: "", options: .regularExpression)
        let core = cleaned.split(separator: "-", maxSplits: 1).first.map(String.init) ?? cleaned
        let parts = core.split(separator: ".").compactMap { Int($0) }
        guard !parts.isEmpty else { return "1" }
        let major = parts.indices.contains(0) ? parts[0] : 0
        let minor = parts.indices.contains(1) ? parts[1] : 0
        let patch = parts.indices.contains(2) ? parts[2] : 0
        return String(major * 10_000 + minor * 100 + patch)
    }
}

#if canImport(Sparkle) && !APP_STORE
extension UpdateController: SPUStandardUserDriverDelegate {
    nonisolated func standardUserDriverWillHandleShowingUpdate(
        _ handleShowingUpdate: Bool,
        forUpdate update: SUAppcastItem,
        state: SPUUserUpdateState
    ) {
        guard handleShowingUpdate else { return }
        Task { @MainActor in
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}
#endif
#endif
