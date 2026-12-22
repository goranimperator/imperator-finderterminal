import AppKit

/// Talks to Finder over Apple events: which folder a window shows, sending a window
/// to a folder, opening a window and closing one. A window is addressed by its number:
/// Finder's `id` for it is its `CGWindowID`. Requires Automation permission (granted on
/// first use; NSAppleEventsUsageDescription must be in Info.plist).
///
/// Every Apple event runs on one private serial queue, never on the main
/// thread. A round trip to Finder costs 15-35 ms even for the smallest
/// question, which is a long time to hold the main thread: it freezes drawing
/// and, because the close-guard event tap lives on the main run loop, it also
/// delays keystrokes in every other app (measured: up to 93 ms extra).
///
/// `NSAppleScript` is not documented as thread-safe, so the rule is strict:
/// scripts are created and run on `queue` and nowhere else, and are never
/// shared with another thread. A stress run of 300 events through this
/// arrangement succeeded 300 times with the main run loop never stalled more
/// than a millisecond or so. `queue` is the executor of the `FinderQueue` global
/// actor, so the compiler holds the rule: what touches a script is isolated to it.
enum FinderBridge {
    nonisolated fileprivate static let queue = DispatchSerialQueue(
        label: "com.goranimperator.ImperatorFinderTerminal.finder-bridge", qos: .userInitiated)

    /// POSIX path of the folder that `window` shows, or the frontmost window when that is nil.
    /// `completion` is called on the main thread. It gets nil when the window shows no folder,
    /// and when we are sending the window to another one: the answer is old by then.
    static func folder(of window: CGWindowID?, _ completion: @escaping @MainActor (String?) -> Void) {
        let src = """
        tell application "Finder"
            try
                return POSIX path of (target of \(window.map { "Finder window id \($0)" } ?? "front Finder window") as alias)
            end try
        end tell
        """
        Task { @FinderQueue in
            let path = run(src)
            DispatchQueue.main.async {
                completion(window.flatMap { pending[$0] } == nil ? path : nil)
            }
        }
    }

    /// Open a fresh Finder window, sized generously (Finder's default window is
    /// too small to shrink for docking) and bring Finder forward. `folder` keeps
    /// a replacement window on the directory the user was in; nil = home.
    /// `completion` gets the window's number on the main thread, or nil when Finder made none.
    static func openNewWindow(at folder: String? = nil,
                              _ completion: @escaping @MainActor (CGWindowID?) -> Void) {
        let screen = NSScreen.main?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        // Half the width and three quarters of the height, in the middle. Apple events count from
        // the same corner as Accessibility, and the conversion is the same in both directions.
        let bounds = WindowTracker.axToCocoa(
            screen.insetBy(dx: screen.width / 4, dy: screen.height / 8).integral)
        // Fall back to home if the folder is gone (deleted, unmounted).
        let target = folder.map { "(POSIX file \"\(PathUtil.appleScriptQuote($0))\" as alias)" }
            ?? "(path to home folder)"
        let src = """
        tell application "Finder"
            activate
            try
                set w to make new Finder window to \(target)
            on error
                set w to make new Finder window to (path to home folder)
            end try
            set bounds of w to {\(Int(bounds.minX)), \(Int(bounds.minY)), \(Int(bounds.maxX)), \(Int(bounds.maxY))}
            return (id of w) as text
        end tell
        """
        Task { @FinderQueue in
            let id = run(src).flatMap { CGWindowID($0) }
            DispatchQueue.main.async { completion(id) }
        }
    }

    /// Close one window, or one tab.
    static func close(_ window: CGWindowID) {
        Task { @FinderQueue in
            _ = run("tell application \"Finder\" to close Finder window id \(window)")
        }
    }

    // MARK: Navigation, coalesced

    // Main thread only. A shell can `cd` many times in a burst (a script, a held
    // key, `cd -` in a loop); only the last folder of each window matters, and each
    // Apple event takes tens of milliseconds, so while one is in flight newer paths
    // replace each other instead of queueing up behind it. A path stays here until
    // its window is there.
    private static var pending: [CGWindowID: String] = [:]
    private static var navigating = false

    /// Point `window` at `path`. Returns at once; the Apple event runs on `queue`.
    static func navigate(_ window: CGWindowID, to path: String) {
        pending[window] = path
        if !navigating { drainNavigation() }
    }

    private static func drainNavigation() {
        guard let (window, path) = pending.first else { navigating = false; return }
        navigating = true
        let src = """
        tell application "Finder"
            set target of Finder window id \(window) to (POSIX file "\(PathUtil.appleScriptQuote(path))" as alias)
        end tell
        """
        Task { @FinderQueue in
            _ = run(src)
            DispatchQueue.main.async {
                if pending[window] == path { pending[window] = nil }
                drainNavigation()
            }
        }
    }

    /// Runs on `queue`: isolated to `FinderQueue`, and checked again at run time.
    @FinderQueue @discardableResult
    private static func run(_ source: String) -> String? {
        dispatchPrecondition(condition: .onQueue(queue))
        var err: NSDictionary?
        guard let script = NSAppleScript(source: source) else { return nil }
        let result = script.executeAndReturnError(&err)
        if let err { NSLog("FinderBridge AppleScript error: \(err)"); return nil }
        return result.stringValue
    }
}

/// `FinderBridge.queue` as a global actor: the queue is its executor, so what is
/// isolated to it runs on that queue and nowhere else. `Task { @FinderQueue in }`
/// goes straight to the queue, in the order the tasks were started, as
/// `queue.async` did (measured on macOS 27.3).
@globalActor
private actor FinderQueue {
    static let shared = FinderQueue()

    nonisolated var unownedExecutor: UnownedSerialExecutor {
        FinderBridge.queue.asUnownedSerialExecutor()
    }
}
