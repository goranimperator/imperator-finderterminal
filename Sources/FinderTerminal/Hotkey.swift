import AppKit
import Carbon.HIToolbox

/// System-wide hotkey via Carbon RegisterEventHotKey (fires regardless of which
/// app is focused, and intercepts the key before Finder sees it). Re-registrable
/// so the user can pick their own shortcut.
@Observable
final class Hotkey {
    static let shared = Hotkey()

    /// Another app has this shortcut to itself, so a press never gets here. macOS says so only
    /// when that app asked for it exclusively. Otherwise both apps get the press.
    private(set) var isTaken = false

    @ObservationIgnored private var ref: EventHotKeyRef?
    @ObservationIgnored private var onFire: () -> Void = {}

    func start(onFire: @escaping () -> Void) {
        self.onFire = onFire
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard),
                                 eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ -> OSStatus in
            Hotkey.shared.onFire()
            return noErr
        }, 1, &spec, nil, nil)
        register()
    }

    /// Take the shortcut in the settings into use.
    func register() {
        // An ordinary request gets a yes even when no press will ever come. So ask for the
        // shortcut alone first, for the answer only: other apps may have it as well.
        isTaken = request(kEventHotKeyExclusive) == eventHotKeyExistsErr
        _ = request(0)
    }

    private func request(_ options: Int) -> Int {
        if let ref { UnregisterEventHotKey(ref); self.ref = nil }
        let hk = AppSettings.hotkey
        let id = EventHotKeyID(signature: OSType(0x46544b59 /* 'FTKY' */), id: 1)
        return Int(RegisterEventHotKey(hk.keyCode, hk.modifiers, id, GetApplicationEventTarget(), OptionBits(options), &ref))
    }

    /// A key alone, or with Shift, is something people type: it would be taken from every app.
    static func allows(modifiers: UInt32) -> Bool {
        modifiers & UInt32(cmdKey | optionKey | controlKey) != 0
    }

    // MARK: Display + conversion helpers

    /// NSEvent modifier flags -> Carbon modifier mask.
    static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var m: UInt32 = 0
        if flags.contains(.command) { m |= UInt32(cmdKey) }
        if flags.contains(.option) { m |= UInt32(optionKey) }
        if flags.contains(.control) { m |= UInt32(controlKey) }
        if flags.contains(.shift) { m |= UInt32(shiftKey) }
        return m
    }

    /// Human-readable shortcut like "⌘⌥§".
    static func display(keyCode: UInt32, modifiers: UInt32) -> String {
        var s = ""
        if modifiers & UInt32(controlKey) != 0 { s += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { s += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { s += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { s += "⌘" }
        return s + keyName(keyCode)
    }

    private static func keyName(_ code: UInt32) -> String {
        let special: [UInt32: String] = [
            36: "↩", 48: "⇥", 49: "Space", 51: "⌫", 53: "⎋",
            123: "←", 124: "→", 125: "↓", 126: "↑",
            122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6",
            98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
        ]
        if let name = special[code] { return name }
        // Translate through the current keyboard layout. The two keys that ISO and ANSI
        // keyboards have in different places (10 and 50) too: § and < on a Swedish one.
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let dataRef = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            return "key\(code)"
        }
        let data = Unmanaged<CFData>.fromOpaque(dataRef).takeUnretainedValue() as Data
        return data.withUnsafeBytes { buf -> String in
            let layout = buf.bindMemory(to: UCKeyboardLayout.self).baseAddress!
            var deadKeys: UInt32 = 0
            var chars = [UniChar](repeating: 0, count: 4)
            var length = 0
            UCKeyTranslate(layout, UInt16(code), UInt16(kUCKeyActionDisplay), 0,
                           UInt32(LMGetKbdType()), UInt32(kUCKeyTranslateNoDeadKeysBit),
                           &deadKeys, chars.count, &length, &chars)
            let s = String(utf16CodeUnits: chars, count: length)
            return s.isEmpty ? "key\(code)" : s.uppercased()
        }
    }
}
