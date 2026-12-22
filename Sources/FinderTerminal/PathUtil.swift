import Foundation

enum PathUtil {
    /// Normalize a filesystem path for loop-safe comparison between Finder and the shell.
    /// Handles `file://` URLs (from OSC 7), percent-encoding, symlinks and trailing slashes.
    static func normalize(_ raw: String) -> String? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return nil }
        if s.contains("://") {
            // OSC 7 gives file://host/path: pull out the path component.
            if let comps = URLComponents(string: s), let p = comps.path.removingPercentEncoding {
                s = p
            } else if let u = URL(string: s) {
                s = u.fileSystemPath
            }
        }
        s = (s as NSString).expandingTildeInPath
        guard s.hasPrefix("/") else { return nil }
        // standardizedFileURL resolves .. and trailing slash consistently.
        return URL(filePath: s, directoryHint: .checkFileSystem).standardizedFileURL.fileSystemPath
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
