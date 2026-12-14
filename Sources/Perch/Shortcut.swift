import Carbon.HIToolbox
import Foundation

/// Control-Option-P from anywhere. This way needs no permission, unlike watching the keyboard.
@MainActor
final class Shortcut {
    static let name = "⌃⌥P"
    private var key: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let action: () -> Void

    init(action: @escaping () -> Void) { self.action = action }

    var isOn = false {
        didSet {
            guard isOn != oldValue else { return }
            if isOn { register() } else if let key { UnregisterEventHotKey(key); self.key = nil }
        }
    }

    private func register() {
        if handler == nil {
            var kind = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, me in
                guard let me else { return noErr }
                MainActor.assumeIsolated { Unmanaged<Shortcut>.fromOpaque(me).takeUnretainedValue().action() }
                return noErr
            }, 1, &kind, Unmanaged.passUnretained(self).toOpaque(), &handler)
        }
        RegisterEventHotKey(UInt32(kVK_ANSI_P), UInt32(controlKey | optionKey), EventHotKeyID(signature: 0x50524348, id: 1),
                            GetApplicationEventTarget(), 0, &key)
    }
}
