import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Registers a system-wide Carbon global hotkey (default: ⌥⌘T) to toggle the floating Apple TV Remote.
final class HotkeyManager {
    static let shared = HotkeyManager()

    private var hotkeyRef: EventHotKeyRef?
    private var handlerInstalled = false
    var onHotkeyPressed: (() -> Void)?

    private let enabledKey = "globalHotkeyEnabled"

    var isEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: enabledKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: enabledKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: enabledKey)
            if newValue { registerDefault() } else { unregister() }
        }
    }

    private init() {}

    func setup(onPressed: @escaping () -> Void) {
        self.onHotkeyPressed = onPressed
        if !handlerInstalled {
            installHandler()
            handlerInstalled = true
        }
        if isEnabled {
            registerDefault()
        }
    }

    private func installHandler() {
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, _, _ in
                DispatchQueue.main.async {
                    HotkeyManager.shared.onHotkeyPressed?()
                }
                return noErr
            },
            1,
            &eventType,
            nil,
            nil
        )
    }

    /// Registers Option + Command + T (`kVK_ANSI_T` = 17).
    func registerDefault() {
        unregister()
        let hotkeyID = EventHotKeyID(signature: OSType(0x4154_5652), id: 1) // "ATVR"
        let modifiers = UInt32(optionKey | cmdKey)
        RegisterEventHotKey(
            UInt32(kVK_ANSI_T),
            modifiers,
            hotkeyID,
            GetApplicationEventTarget(),
            0,
            &hotkeyRef
        )
    }

    func unregister() {
        if let ref = hotkeyRef {
            UnregisterEventHotKey(ref)
            hotkeyRef = nil
        }
    }
}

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

/// Intercepts Mac hardware media keys (Volume Up/Down/Mute, Play/Pause, Skip) via an active
/// CGEventTap ONLY while a Remote window is focused/key, suppressing macOS's own volume HUD
/// and speaker changes and routing them to the Apple TV instead.
/// Requires Accessibility permission in System Settings -> Privacy & Security -> Accessibility.
@MainActor
final class HardwareMediaKeyInterceptor {
    static let shared = HardwareMediaKeyInterceptor()

    private let enabledKey = "hardwareMediaKeysEnabled"
    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var consumedKeyDownCodes = Set<Int32>()

    // NX_KEYTYPE constants from IOKit/hidsystem/ev_keymap.h
    private static let keySoundUp: Int32 = 0
    private static let keySoundDown: Int32 = 1
    private static let keyMute: Int32 = 7
    private static let keyPlay: Int32 = 16
    private static let keyNext: Int32 = 17
    private static let keyPrevious: Int32 = 18
    private static let keyFast: Int32 = 19
    private static let keyRewind: Int32 = 20

    private static let supportedKeys: Set<Int32> = [
        keySoundUp, keySoundDown, keyMute, keyPlay, keyNext, keyPrevious, keyFast, keyRewind
    ]

    var isEnabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: enabledKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: enabledKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: enabledKey)
            if newValue {
                _ = start(promptForAccessibility: false)
            } else {
                stop()
            }
        }
    }

    var isAccessibilityGranted: Bool {
        AXIsProcessTrusted()
    }

    var isRunning: Bool {
        eventTap != nil
    }

    private init() {}

    func startIfEnabled() {
        guard isEnabled, eventTap == nil else { return }
        _ = start(promptForAccessibility: false)
    }

    @discardableResult
    func start(promptForAccessibility: Bool) -> Bool {
        if eventTap != nil { return true }

        if promptForAccessibility && !AXIsProcessTrusted() {
            let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(opts)
        }
        guard AXIsProcessTrusted() else { return false }

        // Event type 14 = NX_SYSDEFINED (hardware media/volume keys)
        let eventMask = CGEventMask(1) << 14
        let refcon = Unmanaged.passUnretained(self).toOpaque()

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: eventMask,
            callback: { _, type, cgEvent, userInfo in
                guard let userInfo else { return Unmanaged.passUnretained(cgEvent) }
                let interceptor = Unmanaged<HardwareMediaKeyInterceptor>.fromOpaque(userInfo).takeUnretainedValue()

                if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                    MainActor.assumeIsolated {
                        if let activeTap = interceptor.eventTap {
                            CGEvent.tapEnable(tap: activeTap, enable: true)
                        }
                    }
                    return Unmanaged.passUnretained(cgEvent)
                }

                let consumed = MainActor.assumeIsolated {
                    interceptor.handle(cgEvent: cgEvent)
                }
                return consumed ? nil : Unmanaged.passUnretained(cgEvent)
            },
            userInfo: refcon
        ) else {
            return false
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.eventTap = tap
        self.runLoopSource = source
        return true
    }

    func stop() {
        consumedKeyDownCodes.removeAll()
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        if let tap = eventTap {
            CFMachPortInvalidate(tap)
            eventTap = nil
        }
    }

    private func handle(cgEvent: CGEvent) -> Bool {
        guard isEnabled,
              let nsEvent = NSEvent(cgEvent: cgEvent),
              nsEvent.type == .systemDefined,
              nsEvent.subtype.rawValue == 8 else {
            return false
        }

        let data1 = nsEvent.data1
        let keyCode = Int32((data1 & 0xFFFF_0000) >> 16)
        guard Self.supportedKeys.contains(keyCode) else { return false }

        let keyFlags = data1 & 0x0000_FFFF
        let keyState = (keyFlags & 0xFF00) >> 8   // 0x0A = keyDown, 0x0B = keyUp
        let isRepeat = (keyFlags & 0x01) != 0

        // Always swallow the matching keyUp for any keyDown we intercepted
        if keyState == 0x0B {
            if consumedKeyDownCodes.remove(keyCode) != nil {
                return true
            }
            return RemoteKeyboardRouter.shared.focusedRemoteState() != nil
        }

        guard keyState == 0x0A else { return false }

        // Only intercept when a Remote window is currently focused/key
        guard let state = RemoteKeyboardRouter.shared.focusedRemoteState(),
              let controller = state.controller else {
            return false
        }

        consumedKeyDownCodes.insert(keyCode)

        switch keyCode {
        case Self.keySoundUp:
            controller.sendCommand("volume_up")
            state.onFeedback("volume_up")
        case Self.keySoundDown:
            controller.sendCommand("volume_down")
            state.onFeedback("volume_down")
        case Self.keyMute:
            if !isRepeat {
                controller.toggleMute()
                state.onFeedback("mute")
            }
        case Self.keyPlay:
            if !isRepeat {
                controller.sendCommand("play_pause")
                state.onFeedback("playPause")
            }
        case Self.keyNext, Self.keyFast:
            if !isRepeat {
                controller.sendCommand("skip_forward")
                state.onFeedback("skip_forward")
            }
        case Self.keyPrevious, Self.keyRewind:
            if !isRepeat {
                controller.sendCommand("skip_backward")
                state.onFeedback("skip_backward")
            }
        default:
            return false
        }

        return true
    }
}
