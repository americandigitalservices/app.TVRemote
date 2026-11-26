import AppKit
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
