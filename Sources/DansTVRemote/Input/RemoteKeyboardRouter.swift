import AppKit

/// Centralized local keyboard router installed at app launch (before MenuBarExtra opens)
/// so Escape (Back/Menu) is intercepted ahead of AppKit's menu-bar dismissal monitors,
/// while strictly scoping shortcuts to open, visible Remote windows.
@MainActor
final class RemoteKeyboardRouter {
    static let shared = RemoteKeyboardRouter()

    struct WindowState {
        weak var window: NSWindow?
        weak var controller: RemoteController?
        var isRemoteTab: Bool
        var isTextFieldFocused: Bool
        var isDevicePickerOpen: Bool
        var onFeedback: (String) -> Void
        var onToggleKeyboardBar: () -> Void
        var onUnfocusTextField: () -> Void
    }

    private var statesByWindowId: [ObjectIdentifier: WindowState] = [:]
    private var monitor: Any?
    private var resignObserver: NSObjectProtocol?
    private var becomeKeyObserver: NSObjectProtocol?
    private var closeObserver: NSObjectProtocol?
    private var heldCommand: CompanionHidCommand?
    private weak var heldController: RemoteController?

    private init() {}

    func install() {
        guard monitor == nil else { return }

        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            let consumed = MainActor.assumeIsolated {
                self?.handle(event) ?? false
            }
            return consumed ? nil : event
        }

        resignObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.releaseHeldIfNeeded()
            }
        }

        becomeKeyObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                HardwareMediaKeyInterceptor.shared.startIfEnabled()
                self?.refreshAccessibilityOnControllers()
            }
        }

        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let win = note.object as? NSWindow
            Task { @MainActor in
                if let win {
                    self?.unregister(window: win)
                }
                self?.releaseHeldIfNeeded()
            }
        }
    }

    func register(window: NSWindow, state: WindowState) {
        install()
        statesByWindowId[ObjectIdentifier(window)] = state
    }

    func unregister(window: NSWindow) {
        statesByWindowId.removeValue(forKey: ObjectIdentifier(window))
    }

    private func releaseHeldIfNeeded() {
        if let cmd = heldCommand {
            heldController?.sendButtonUp(cmd)
            heldCommand = nil
            heldController = nil
        }
    }

    private func refreshAccessibilityOnControllers() {
        let granted = HardwareMediaKeyInterceptor.shared.isAccessibilityGranted
        for state in statesByWindowId.values {
            state.controller?.refreshAccessibilityStatus(granted: granted)
        }
    }

    private func activeState(for event: NSEvent) -> WindowState? {
        // Prune deallocated windows
        statesByWindowId = statesByWindowId.filter { $0.value.window != nil }

        // If the event targets a specific window (e.g. a sheet, popover, or NSMenu),
        // only handle it when that exact window is a visible Remote window.
        if let win = event.window {
            if let state = statesByWindowId[ObjectIdentifier(win)], win.isVisible {
                return state
            }
            return nil
        }

        // Fallback when event.window is nil: use whichever registered Remote window is key & visible
        if let keyWin = NSApp.keyWindow,
           let state = statesByWindowId[ObjectIdentifier(keyWin)],
           keyWin.isVisible {
            return state
        }

        return nil
    }

    /// Returns `true` if the event was handled and should be consumed.
    private func handle(_ event: NSEvent) -> Bool {
        guard let state = activeState(for: event),
              let controller = state.controller else {
            return false
        }

        // Always allow clean release of a key that started in Remote mode
        if event.type == .keyUp, let held = heldCommand,
           mappedHidCommand(for: event.keyCode) == held {
            heldCommand = nil
            heldController = nil
            controller.sendButtonUp(held)
            return true
        }

        // Escape inside an active text field unfocuses it cleanly instead of getting stuck
        if state.isTextFieldFocused {
            if event.type == .keyDown && event.keyCode == 53 &&
                event.modifierFlags.intersection([.command, .option, .control]).isEmpty {
                state.onUnfocusTextField()
                return true
            }
            return false
        }

        guard !controller.isPairingInProgress,
              !state.isDevicePickerOpen,
              state.isRemoteTab,
              event.modifierFlags.intersection([.command, .option, .control]).isEmpty else {
            return false
        }

        if let cmd = mappedHidCommand(for: event.keyCode) {
            if event.type == .keyDown {
                if !event.isARepeat {
                    if let prev = heldCommand, prev != cmd {
                        heldController?.sendButtonUp(prev)
                    }
                    heldCommand = cmd
                    heldController = controller
                    controller.sendButtonDown(cmd)
                    state.onFeedback("\(cmd)")
                }
                return true
            } else if event.type == .keyUp {
                if heldCommand == cmd {
                    heldCommand = nil
                    heldController = nil
                }
                controller.sendButtonUp(cmd)
                return true
            }
        }

        if event.type == .keyDown && !event.isARepeat {
            let chars = event.charactersIgnoringModifiers?.lowercased() ?? ""
            if chars == "+" || chars == "=" {
                controller.sendCommand("volume_up")
                state.onFeedback("volume_up")
                return true
            } else if chars == "-" {
                controller.sendCommand("volume_down")
                state.onFeedback("volume_down")
                return true
            } else if chars == "m" {
                controller.toggleMute()
                state.onFeedback("mute")
                return true
            } else if chars == "[" {
                controller.sendCommand("skip_backward")
                state.onFeedback("skip_backward")
                return true
            } else if chars == "]" {
                controller.sendCommand("skip_forward")
                state.onFeedback("skip_forward")
                return true
            } else if chars == "k" {
                state.onToggleKeyboardBar()
                return true
            }
        }

        return false
    }

    /// Returns the active Remote window state ONLY when a Remote window is currently
    /// focused/key, visible, on the Remote tab, and not blocked by a text field, popover, or pairing sheet.
    func focusedRemoteState() -> WindowState? {
        statesByWindowId = statesByWindowId.filter { $0.value.window != nil }
        guard let keyWin = NSApp.keyWindow,
              keyWin.isVisible,
              keyWin.isKeyWindow,
              let state = statesByWindowId[ObjectIdentifier(keyWin)],
              let controller = state.controller,
              !controller.isPairingInProgress,
              !state.isTextFieldFocused,
              !state.isDevicePickerOpen,
              state.isRemoteTab else {
            return nil
        }
        return state
    }

    private func mappedHidCommand(for keyCode: UInt16) -> CompanionHidCommand? {
        switch keyCode {
        case 126: return .up
        case 125: return .down
        case 123: return .left
        case 124: return .right
        case 36, 76: return .select   // Return / Enter
        case 53, 51: return .menu     // Escape or Delete/Backspace (hold on tvOS = Home!)
        case 4: return .home          // H (hold on tvOS = Control Center!)
        case 49: return .playPause    // Space
        default: return nil
        }
    }
}
