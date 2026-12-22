import AppKit
import Testing
@testable import FinderTerminal

@Test func aThemeChoiceSurvivesStorage() {
    let id = UUID()
    let choices: [ThemeSelection] = [.profile, .custom(id)] + BuiltInTheme.allCases.map { .preset($0) }
    for choice in choices {
        #expect(ThemeSelection.parse(choice.storageValue) == choice)
    }
}

@Test func anUnknownThemeChoiceFallsBackToTheProfile() {
    #expect(ThemeSelection.parse(nil) == .profile)
    #expect(ThemeSelection.parse("") == .profile)
    #expect(ThemeSelection.parse("preset:No Such Theme") == .profile)
    #expect(ThemeSelection.parse("custom:not-an-id") == .profile)
}

@Test func theFirstVersionsThemeNamesStillWork() {
    #expect(ThemeSelection.parse("Terminal.app Profile") == .profile)
    #expect(ThemeSelection.parse("Custom") == .profile)
    #expect(ThemeSelection.parse(BuiltInTheme.pro.rawValue) == .preset(.pro))
}

@Test func aColorSurvivesStorage() {
    for value in 0...255 {
        let opaque = String(format: "#%02X%02X%02X", value, 255 - value, value / 2)
        #expect(NSColor(hex: opaque)?.hexString == opaque)
    }
    #expect(NSColor(hex: "#10203040")?.hexString == "#10203040")
    #expect(NSColor(hex: "#12345") == nil)
    #expect(NSColor(hex: "#GGGGGG") == nil)
}
