import Foundation

extension URL {
    /// The path as the deprecated `path` property gives it: percent decoded,
    /// with no trailing slash. `path(percentEncoded:)` keeps the slash a
    /// directory URL ends with, and every path compare and stored path here
    /// was built without it. The two differ only for an encoded slash or NUL
    /// (`%2F`, `%00`), which no file path produces.
    nonisolated var fileSystemPath: String {
        var path = path(percentEncoded: false)
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }
}
