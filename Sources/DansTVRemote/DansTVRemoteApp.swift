import SwiftUI
import AppKit

@main
struct DansTVRemoteApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var controller = RemoteController()
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some Scene {
        MenuBarExtra("Dan's TV Remote", image: "MenuBarIcon") {
            RemoteView(
                controller: controller,
                isFloatingWindow: false,
                onToggleFloating: {
                    openFloatingRemote()
                }
            )
            .onAppear {
                wireAppDelegate()
            }
        }
        .menuBarExtraStyle(.window)

        Window("Dan's TV Remote", id: "floating-remote") {
            RemoteView(
                controller: controller,
                isFloatingWindow: true,
                onToggleFloating: {
                    dismissWindow(id: "floating-remote")
                }
            )
            .background(FloatingWindowConfigurator())
            .onAppear {
                wireAppDelegate()
            }
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
    }

    private func openFloatingRemote() {
        openWindow(id: "floating-remote")
        NSApp.activate(ignoringOtherApps: true)
    }

    private func wireAppDelegate() {
        appDelegate.controller = controller
        appDelegate.onToggleFloating = { [openWindow, dismissWindow] in
            if let existing = NSApp.windows.first(where: { $0.identifier?.rawValue == "floating-remote" }),
               existing.isVisible, existing.isOnActiveSpace {
                dismissWindow(id: "floating-remote")
            } else {
                openWindow(id: "floating-remote")
                NSApp.activate(ignoringOtherApps: true)
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var controller: RemoteController?
    var onToggleFloating: (() -> Void)?

    private var isRunningUnitTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        guard !isRunningUnitTests else { return }
        // Register local keyboard monitor before MenuBarExtra opens so Escape (Back/Menu)
        // is intercepted ahead of AppKit's menu-bar popover dismissal handlers.
        Task { @MainActor in
            RemoteKeyboardRouter.shared.install()
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !isRunningUnitTests else { return }
        NSApp.setActivationPolicy(.accessory)
        Task { @MainActor in
            _ = UpdateController.shared
            RemoteKeyboardRouter.shared.install()
            HardwareMediaKeyInterceptor.shared.startIfEnabled()
        }
        HotkeyManager.shared.setup { [weak self] in
            self?.onToggleFloating?()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        Task { @MainActor in
            HardwareMediaKeyInterceptor.shared.stop()
            controller?.shutdown()
        }
    }
}

/// Configures the floating remote window to stay on top across Spaces and persists its screen position.
struct FloatingWindowConfigurator: NSViewRepresentable {
    private static let posXKey = "floatingRemoteOriginX"
    private static let posYKey = "floatingRemoteOriginY"

    final class Coordinator {
        var moveObserver: NSObjectProtocol?

        deinit {
            if let moveObserver {
                NotificationCenter.default.removeObserver(moveObserver)
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let coordinator = context.coordinator
        DispatchQueue.main.async {
            guard let window = view.window else { return }
            window.level = .floating
            window.isMovableByWindowBackground = true
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            window.titlebarAppearsTransparent = true
            window.backgroundColor = NSColor(red: 0.09, green: 0.09, blue: 0.11, alpha: 1.0)

            // Restore remembered position if within visible screen bounds
            let defaults = UserDefaults.standard
            if defaults.object(forKey: Self.posXKey) != nil && defaults.object(forKey: Self.posYKey) != nil {
                let saved = NSPoint(x: defaults.double(forKey: Self.posXKey), y: defaults.double(forKey: Self.posYKey))
                if NSScreen.screens.contains(where: { $0.visibleFrame.contains(saved) }) {
                    window.setFrameOrigin(saved)
                }
            }

            // Save position whenever moved (cleanly removed when window dismantles)
            if let existing = coordinator.moveObserver {
                NotificationCenter.default.removeObserver(existing)
            }
            coordinator.moveObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didMoveNotification,
                object: window,
                queue: .main
            ) { [weak window] _ in
                guard let origin = window?.frame.origin else { return }
                UserDefaults.standard.set(Double(origin.x), forKey: Self.posXKey)
                UserDefaults.standard.set(Double(origin.y), forKey: Self.posYKey)
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        if let observer = coordinator.moveObserver {
            NotificationCenter.default.removeObserver(observer)
            coordinator.moveObserver = nil
        }
    }
}
