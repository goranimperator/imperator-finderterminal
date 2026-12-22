import Testing
@testable import FinderTerminal

@Test func versionsCompareNumberByNumber() {
    #expect(UpdateChecker.isNewer("1.0.10", than: "1.0.9"))
    #expect(!UpdateChecker.isNewer("1.0.9", than: "1.0.10"))
    #expect(!UpdateChecker.isNewer("1.2.0.0", than: "1.2.0.0"))
}

@Test func aMissingPartCountsAsZero() {
    #expect(UpdateChecker.isNewer("1.2.0.1", than: "1.2.0"))
    #expect(!UpdateChecker.isNewer("1.2", than: "1.2.0.0"))
    #expect(UpdateChecker.isNewer("1.3", than: "1.2.9.9"))
}
