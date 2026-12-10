import SwiftUI
import AppKit

// MARK: - Circular Clickpad Trackpad Scroll Monitor

struct ClickpadScrollMonitor: NSViewRepresentable {
    let isEnabled: Bool
    let onScroll: (NSEvent) -> Bool
    let onTeardown: () -> Void

    func makeNSView(context: Context) -> ClickpadScrollNSView {
        let view = ClickpadScrollNSView()
        view.isScrollEnabled = isEnabled
        view.onScroll = onScroll
        view.onTeardown = onTeardown
        return view
    }

    func updateNSView(_ nsView: ClickpadScrollNSView, context: Context) {
        nsView.isScrollEnabled = isEnabled
        nsView.onScroll = onScroll
        nsView.onTeardown = onTeardown
    }

    static func dismantleNSView(_ nsView: ClickpadScrollNSView, coordinator: ()) {
        nsView.tearDown()
    }
}

final class ClickpadScrollNSView: NSView {
    var isScrollEnabled = true
    var onScroll: ((NSEvent) -> Bool)?
    var onTeardown: (() -> Void)?
    private var monitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            installMonitorIfNeeded()
        } else {
            tearDown()
        }
    }

    private func installMonitorIfNeeded() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            let consumed = MainActor.assumeIsolated {
                guard let self,
                      self.isScrollEnabled,
                      let win = self.window,
                      win.isVisible,
                      event.window === win else {
                    return false
                }
                let pt = self.convert(event.locationInWindow, from: nil)
                let radius = min(self.bounds.width, self.bounds.height) / 2
                let dx = pt.x - self.bounds.midX
                let dy = pt.y - self.bounds.midY
                guard radius > 0, (dx * dx + dy * dy) <= (radius * radius) else {
                    return false
                }
                return self.onScroll?(event) ?? false
            }
            return consumed ? nil : event
        }
    }

    func tearDown() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        Task { @MainActor [onTeardown] in
            onTeardown?()
        }
    }

    deinit {
        if let monitor {
            NSEvent.removeMonitor(monitor)
        }
    }
}

// MARK: - Window Anchor for Scoped Keyboard Routing

struct RemoteWindowAnchor: NSViewRepresentable {
    let controller: RemoteController
    let isRemoteTab: Bool
    let isTextFieldFocused: Bool
    let isDevicePickerOpen: Bool
    let onFeedback: (String) -> Void
    let onToggleKeyboardBar: () -> Void
    let onUnfocusTextField: () -> Void
    var onScreenHeightChange: ((CGFloat) -> Void)? = nil

    func makeNSView(context: Context) -> WindowObserverNSView {
        let view = WindowObserverNSView()
        view.onWindowChange = { [self] window in
            sync(window: window)
        }
        view.onScreenHeightChange = onScreenHeightChange
        return view
    }

    func updateNSView(_ nsView: WindowObserverNSView, context: Context) {
        nsView.onWindowChange = { [self] window in
            sync(window: window)
        }
        nsView.onScreenHeightChange = onScreenHeightChange
        if let window = nsView.window {
            sync(window: window)
            if let h = window.screen?.frame.height, let cb = onScreenHeightChange {
                Task { @MainActor in cb(h) }
            }
        }
    }

    static func dismantleNSView(_ nsView: WindowObserverNSView, coordinator: ()) {
        if let window = nsView.lastWindow {
            Task { @MainActor in
                RemoteKeyboardRouter.shared.unregister(window: window)
            }
        }
    }

    private func sync(window: NSWindow) {
        let state = RemoteKeyboardRouter.WindowState(
            window: window,
            controller: controller,
            isRemoteTab: isRemoteTab,
            isTextFieldFocused: isTextFieldFocused,
            isDevicePickerOpen: isDevicePickerOpen,
            onFeedback: onFeedback,
            onToggleKeyboardBar: onToggleKeyboardBar,
            onUnfocusTextField: onUnfocusTextField
        )
        Task { @MainActor in
            RemoteKeyboardRouter.shared.register(window: window, state: state)
        }
    }
}

final class WindowObserverNSView: NSView {
    weak var lastWindow: NSWindow?
    var onWindowChange: ((NSWindow) -> Void)?
    var onScreenHeightChange: ((CGFloat) -> Void)?
    private var screenObserver: NSObjectProtocol?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
        if let prev = lastWindow, prev !== window {
            Task { @MainActor in
                RemoteKeyboardRouter.shared.unregister(window: prev)
            }
        }
        lastWindow = window
        if let window {
            onWindowChange?(window)
            if let h = window.screen?.frame.height, let cb = onScreenHeightChange {
                Task { @MainActor in cb(h) }
            }
            screenObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.didChangeScreenNotification,
                object: window,
                queue: .main
            ) { [weak self, weak window] _ in
                if let h = window?.screen?.frame.height {
                    self?.onScreenHeightChange?(h)
                }
            }
        }
    }

    deinit {
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
        }
    }
}
