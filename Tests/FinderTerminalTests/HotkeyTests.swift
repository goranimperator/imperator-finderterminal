import Carbon.HIToolbox
import Testing
@testable import FinderTerminal

@Test func aShortcutNeedsMoreThanShift() {
    for key in [cmdKey, optionKey, controlKey] {
        #expect(Hotkey.allows(modifiers: UInt32(key)))
        #expect(Hotkey.allows(modifiers: UInt32(key | shiftKey)))
    }
    #expect(!Hotkey.allows(modifiers: UInt32(shiftKey)))
    #expect(!Hotkey.allows(modifiers: 0))
}

@Test func aShortcutIsWrittenInMacOrder() {
    let all = UInt32(cmdKey | optionKey | controlKey | shiftKey)
    #expect(Hotkey.display(keyCode: UInt32(kVK_F1), modifiers: all) == "\u{2303}\u{2325}\u{21E7}\u{2318}F1")
}
