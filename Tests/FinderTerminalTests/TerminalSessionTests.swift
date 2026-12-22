import Testing
@testable import FinderTerminal

@Test func theWarningNamesEachProgramOnce() {
    #expect(TerminalSession.warning(about: ["vim"]) == "This ends the running program: vim.")
    #expect(TerminalSession.warning(about: ["node", "cat", "node"])
            == "This ends the running programs: cat, node.")
}
