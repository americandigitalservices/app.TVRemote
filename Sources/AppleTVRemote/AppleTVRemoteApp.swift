import SwiftUI
import AppKit

@main
struct AppleTVRemoteApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var controller = RemoteController()
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some Scene {
        MenuBarExtra("Apple TV Remote", systemImage: "appletvremote.gen4.fill") {
            RemoteView(
                controller: controller,
                isFloatingWindow: false,
                onToggleFloating: {
                    openWindow(id: "floating-remote")
                    NSApp.activate(ignoringOtherApps: true)
                }
            )
            .onAppear {
                appDelegate.controller = controller
            }
        }
        .menuBarExtraStyle(.window)

        Window("Apple TV Remote", id: "floating-remote") {
            RemoteView(
                controller: controller,
                isFloatingWindow: true,
                onToggleFloating: {
                    dismissWindow(id: "floating-remote")
                }
            )
            .background(FloatingWindowConfigurator())
            .onAppear {
                appDelegate.controller = controller
            }
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var controller: RemoteController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
    }

    func applicationWillTerminate(_ notification: Notification) {
        Task { @MainActor in
            controller?.shutdown()
        }
    }
}

struct FloatingWindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            if let window = view.window {
                window.level = .floating
                window.isMovableByWindowBackground = true
                window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
                window.titlebarAppearsTransparent = true
                window.backgroundColor = NSColor(red: 0.09, green: 0.09, blue: 0.11, alpha: 1.0)
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
