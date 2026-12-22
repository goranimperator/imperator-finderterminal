import Foundation
import Testing
@testable import FinderTerminal

@Test func aFolderHasOneForm() {
    #expect(PathUtil.normalize("/Users/Shared/Documents/") == "/Users/Shared/Documents")
    #expect(PathUtil.normalize("/Users/Shared/a/../b") == "/Users/Shared/b")
    #expect(PathUtil.normalize("/") == "/")
    #expect(PathUtil.normalize("/private/tmp") == "/tmp")
    #expect(PathUtil.normalize("/Users/Shared/50% off") == "/Users/Shared/50% off")
    #expect(PathUtil.normalize("/Users/Shared/ends with a space /") == "/Users/Shared/ends with a space ")
    #expect(PathUtil.normalize("") == nil)
    #expect(PathUtil.normalize("Documents") == nil)
}

@Test func aReportIsDecodedOnce() {
    let me = ["Gorans-Mac.local"]
    #expect(PathUtil.folder(inReport: "file://Gorans-Mac.local/Users/Shared/My%20Folder", from: me) == "/Users/Shared/My Folder")
    #expect(PathUtil.folder(inReport: "file://Gorans-Mac.local/tmp/a%2520b", from: me) == PathUtil.normalize("/tmp/a%20b"))
    #expect(PathUtil.folder(inReport: "file://Gorans-Mac.local/Users/Shared/50%25%20off", from: me) == "/Users/Shared/50% off")
    #expect(PathUtil.folder(inReport: "file://Gorans-Mac.local/Users/Shared/caf%C3%A9%23%3F", from: me) == "/Users/Shared/café#?")
    #expect(PathUtil.folder(inReport: "file://Gorans-Mac.local/Users/Shared/space%20", from: me) == "/Users/Shared/space ")
    #expect(PathUtil.folder(inReport: "/Users/Shared/plain", from: me) == "/Users/Shared/plain")
}

@Test func aReportFromAnotherComputerIsRefused() {
    let me = ["Gorans-Mac.local"]
    #expect(PathUtil.folder(inReport: "file://server.example.com/etc", from: me) == nil)
    #expect(PathUtil.folder(inReport: "https://Gorans-Mac.local/etc", from: me) == nil)
    #expect(PathUtil.folder(inReport: "", from: me) == nil)
}

@Test func aReportFromThisMacIsTaken() {
    let me = ["Gorans-Mac.local"]
    for host in ["", "localhost", "Gorans-Mac.local", "gorans-mac.local", "Gorans-Mac", "Gorans-Mac.example.com"] {
        #expect(PathUtil.folder(inReport: "file://\(host)/etc", from: me) == "/etc", "host \(host)")
    }
    // The shell keeps the name it started with after the Mac has got another one.
    #expect(PathUtil.folder(inReport: "file://old-name.local/etc", from: ["old-name.local", "new-name"]) == "/etc")
    #expect(PathUtil.folder(inReport: "file://\(PathUtil.hostName)/etc", from: [PathUtil.hostName]) == "/etc")
}

@Test func aLinkAndAnotherLetterCaseAreTheSameFolder() async throws {
    let base = FileManager.default.temporaryDirectory.appending(path: "ft-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: base) }
    let real = base.appending(path: "Real"), other = base.appending(path: "Other"), link = base.appending(path: "link")
    for folder in [real, other] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)

    #expect(await PathUtil.isSameFolder(real.path(), link.path()))
    #expect(!(await PathUtil.isSameFolder(real.path(), other.path())))
    #expect(!(await PathUtil.isSameFolder(real.path(), base.path() + "/gone")))
    // Only where the volume itself makes no difference between the two.
    let lower = base.path() + "/real"
    if FileManager.default.fileExists(atPath: lower) {
        #expect(await PathUtil.isSameFolder(real.path(), lower))
    }
}

@Test func aControlCharacterIsNeverTyped() {
    #expect(!PathUtil.canBeTyped("/tmp/holiday\u{15}touch x;"))
    #expect(!PathUtil.canBeTyped("/tmp/two\nlines"))
    #expect(!PathUtil.canBeTyped("/tmp/\u{7F}"))
    #expect(PathUtil.canBeTyped("/tmp/café 'final' (2) 🍕"))
}

@Test func quotesHold() {
    #expect(PathUtil.shellQuote("/tmp/it's") == "'/tmp/it'\\''s'")
    #expect(PathUtil.shellQuote("/tmp/$(date) `id`") == "'/tmp/$(date) `id`'")
    #expect(PathUtil.appleScriptQuote("/tmp/a\"b\\c") == "/tmp/a\\\"b\\\\c")
}
