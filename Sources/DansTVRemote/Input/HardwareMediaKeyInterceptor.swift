import AppKit
import ApplicationServices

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
