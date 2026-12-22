import Darwin
import Foundation

enum PathUtil {
    /// A folder's path in one fixed form, so Finder's and the shell's can be compared: `..`
    /// resolved, no trailing slash, and `/tmp` for `/private/tmp`. Only a `/private` path is
    /// looked up on disk. The hint keeps the rest from it: a folder on a network volume that has
    /// stopped answering would hold the main thread.
    static func normalize(_ path: String) -> String? {
        guard path.hasPrefix("/") else { return nil }
        return URL(filePath: path, directoryHint: .notDirectory).standardizedFileURL.fileSystemPath
    }

    /// The folder in a shell's report (OSC 7, `file://host/path`), or nil when it is not one on
    /// this Mac. A shell at the far end of an ssh session sends the same report about its own
    /// folders, and Finder went to whatever had that path here.
    static func folder(inReport report: String, from hosts: [String]) -> String? {
        guard !report.hasPrefix("/") else { return normalize(report) }
        guard let url = URL(string: report), url.isFileURL else { return nil }
        let host = shortName(url.host() ?? "")
        guard host.isEmpty || host == "localhost" || hosts.contains(where: { shortName($0) == host })
        else { return nil }
        return normalize(url.fileSystemPath)
    }

    /// The first part of a host name. The rest changes with the network: `mac.local` at home can
    /// be `mac.example.com` at work, while a shell keeps the name it started with.
    private static func shortName(_ host: String) -> String {
        host.lowercased().split(separator: ".").first.map(String.init) ?? ""
    }

    /// This Mac's name, as a shell puts it in `$HOST`. Not `ProcessInfo.hostName`, which can wait
    /// for a name server.
    static var hostName: String {
        var name = [CChar](repeating: 0, count: Int(MAXHOSTNAMELEN) + 1)
        gethostname(&name, name.count - 1)
        return String(decoding: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }

    /// Whether two paths lead to the same folder, one of them through a link or in another letter
    /// case. Off the main thread, because this one does ask the disk.
    @concurrent nonisolated static func isSameFolder(_ a: String, _ b: String) async -> Bool {
        var first = stat(), second = stat()
        return stat(a, &first) == 0 && stat(b, &second) == 0
            && first.st_dev == second.st_dev && first.st_ino == second.st_ino
    }

    /// Whether a path can be typed into a terminal. Quotes protect it from the shell, not from
    /// the line editor in front of the shell, where a control character is a key: a folder with
    /// Ctrl-U in its name cleared the line, and the rest of the name ran as a command.
    static func canBeTyped(_ path: String) -> Bool {
        !path.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
    }

    /// Wrap a path as a single-quoted shell token.
    static func shellQuote(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Escape a string for embedding inside an AppleScript double-quoted literal.
    static func appleScriptQuote(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
         .replacingOccurrences(of: "\"", with: "\\\"")
    }
}
