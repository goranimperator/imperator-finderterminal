import AppKit
import ApplicationServices

/// Accessibility-based control of the frontmost Finder window: read its frame,
/// resize it (to make room for the docked terminal), and observe move/resize/
/// navigation/close events.
final class WindowTracker {
    private var observer: AXObserver?
    private var observing: [(element: AXUIElement, note: String)] = []
    private(set) var window: AXUIElement?
    /// The window server's number for the tracked window, which is Finder's own `id` for it too.
    private(set) var windowID: CGWindowID?

    var onGeometryChange: (() -> Void)?   // moved / resized
    var onFolderChange: (() -> Void)?     // title changed ~= navigated
    var onWindowClosed: (() -> Void)?     // window destroyed
    var onVisibilityChange: (() -> Void)? // minimised / restored
    var onMainWindowChange: (() -> Void)? // another Finder window, or another tab, came forward

    static var isTrusted: Bool { AXIsProcessTrusted() }

    static let finderID = "com.apple.finder"

    static var finder: NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: finderID).first
    }

    // MARK: Accessibility reads

    /// Works, but is not among the names Accessibility publishes.
    private static let fullScreen = "AXFullScreen"

    private static func value(_ attribute: String, of element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success ? value : nil
    }

    private static func flag(_ attribute: String, of element: AXUIElement) -> Bool {
        value(attribute, of: element) as? Bool ?? false
    }

    /// Top-left origin, the same coordinate space as CGWindowList and CGEvent.
    private static func frame(of element: AXUIElement) -> CGRect? {
        guard let position = value(kAXPositionAttribute, of: element),
              let size = value(kAXSizeAttribute, of: element) else { return nil }
        var frame = CGRect.zero
        AXValueGetValue(position as! AXValue, .cgPoint, &frame.origin)
        AXValueGetValue(size as! AXValue, .cgSize, &frame.size)
        return frame
    }

    private static func windows(of app: AXUIElement) -> [AXUIElement] {
        value(kAXWindowsAttribute, of: app) as? [AXUIElement] ?? []
    }

    // MARK: The tracked window

    /// True for real, user-facing Finder windows: filters out the desktop window,
    /// which Finder also reports (it spans the whole screen and must never be docked to).
    private static func isStandardWindow(_ w: AXUIElement) -> Bool {
        // A fullscreen window is a real window whatever subrole it reports; the
        // desktop never carries the fullscreen attribute.
        value(kAXSubroleAttribute, of: w) as? String == kAXStandardWindowSubrole
            || flag(fullScreen, of: w)
    }

    /// Grab the frontmost Finder window as the tracked window. Returns its Cocoa frame, or nil
    /// when there is no window that can be told apart from the others.
    @discardableResult
    func attachToFrontWindow() -> CGRect? {
        stopObserving()
        window = nil
        windowID = nil
        guard let pid = Self.finder?.processIdentifier else { return nil }
        let app = AXUIElementCreateApplication(pid)
        if let main = Self.value(kAXMainWindowAttribute, of: app).map({ $0 as! AXUIElement }),
           Self.isStandardWindow(main) {
            window = main
        } else {
            window = Self.windows(of: app).first(where: Self.isStandardWindow)
        }
        windowID = windowNumber()
        return windowID == nil ? nil : currentFrame()
    }

    /// Re-attach to a specific window by its CGWindowID. Used when a fullscreen
    /// transition replaces the AX element of a window that is still very much
    /// alive. Returns its Cocoa frame.
    @discardableResult
    func attach(windowID: CGWindowID) -> CGRect? {
        stopObserving()
        window = nil
        self.windowID = nil
        guard let pid = Self.finder?.processIdentifier else { return nil }
        for candidate in Self.windows(of: AXUIElementCreateApplication(pid))
        where Self.isStandardWindow(candidate) {
            window = candidate
            if windowNumber() == windowID {
                self.windowID = windowID
                return currentFrame()
            }
        }
        window = nil
        return nil
    }

    /// Go on with the window that `other` is attached to.
    func move(to other: WindowTracker) {
        stopObserving()
        window = other.window
        windowID = other.windowID
        startObserving()
    }

    /// True when the window has more tabs than the one in front. Finder makes a window of every
    /// tab, all with the same frame, and Accessibility lists only the one that is shown.
    var hasTabs: Bool {
        guard let window else { return false }
        let children = { (element: AXUIElement) in
            Self.value(kAXChildrenAttribute, of: element) as? [AXUIElement] ?? []
        }
        var parts = children(window)
        if isFullScreen { parts += parts.flatMap(children) }    // the tab bar is a step further in
        return parts.contains { part in
            var tabs: CFIndex = 0
            return AXUIElementGetAttributeValueCount(part, kAXTabsAttribute as CFString, &tabs) == .success
                && tabs > 1
        }
    }

    /// Is this window still known to the window server (any space)?
    static func exists(windowID: CGWindowID) -> Bool { all.contains(windowID) }

    /// Every window there is, shown or not. Finder has one for each tab.
    static var all: Set<CGWindowID> {
        let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
        return Set(list.compactMap { $0[kCGWindowNumber as String] as? CGWindowID })
    }

    /// Is this window on the space we are looking at? One on another space, in the Dock or in a
    /// hidden app is not, and neither is one whose space is still sliding in.
    static func isOnScreen(windowID: CGWindowID) -> Bool {
        guard let list = serverInfo(windowID: windowID) else { return true }
        return list.first?[kCGWindowIsOnscreen as String] as? Bool ?? false
    }

    /// Cocoa frame of a window as the window server has it right now, ahead of Accessibility.
    static func serverFrame(windowID: CGWindowID) -> CGRect? {
        guard let bounds = serverInfo(windowID: windowID)?.first?[kCGWindowBounds as String] as? NSDictionary
        else { return nil }
        return CGRect(dictionaryRepresentation: bounds).map(axToCocoa)
    }

    private static func serverInfo(windowID: CGWindowID) -> [[String: Any]]? {
        CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]]
    }

    /// True while Finder is hidden (Cmd-H).
    static var isFinderHidden: Bool { finder?.isHidden ?? false }

    /// Cocoa (bottom-left origin, global) frame of the tracked window.
    func currentFrame() -> CGRect? {
        window.flatMap(Self.frame).map(Self.axToCocoa)
    }

    /// True while the window owns a fullscreen space. Such a window cannot be
    /// resized through AX, the space fixes its frame, so the terminal has to
    /// overlay it instead of docking beside it.
    var isFullScreen: Bool { fullScreenState ?? false }

    /// nil when Finder does not answer.
    var fullScreenState: Bool? { window.flatMap { Self.value(Self.fullScreen, of: $0) as? Bool } }

    /// Finder applies AX position/size writes asynchronously; reading straight
    /// back returns the old frame. Poll briefly until the frame changes.
    func settledFrame(after previous: CGRect) -> CGRect? {
        let deadline = Date().addingTimeInterval(0.15)
        while Date() < deadline {
            if let f = currentFrame(), f != previous { return f }
            usleep(20_000)
        }
        return currentFrame()
    }

    /// Accessibility's own number for a window. Private, but the only exact answer: the frame
    /// cannot tell two tabs apart, nor two windows of the same size in the same place.
    private static let numberOf: (@convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError)? = {
        let everywhere = UnsafeMutableRawPointer(bitPattern: -2)    // RTLD_DEFAULT
        guard let ptr = dlsym(everywhere, "_AXUIElementGetWindow") else { return nil }
        return unsafeBitCast(ptr, to: (@convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError).self)
    }()

    /// CGWindowID of the tracked window.
    private func windowNumber() -> CGWindowID? {
        if let numberOf = Self.numberOf {
            var id: CGWindowID = 0
            guard let window, numberOf(window, &id) == .success, id != 0 else { return nil }
            return id
        }
        // A macOS without that call: match the AX frame against Finder's windows.
        // On-screen first (cheapest, unambiguous). A window in a fullscreen space
        // that is not the space being shown is absent from that list, so fall
        // back to every window before giving up.
        return windowNumber(options: [.optionOnScreenOnly]) ?? windowNumber(options: [.optionAll])
    }

    private func windowNumber(options: CGWindowListOption) -> CGWindowID? {
        guard let pid = Self.finder?.processIdentifier, let raw = window.flatMap(Self.frame),
              let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID)
                as? [[String: Any]] else { return nil }
        for info in list {
            guard let owner = info[kCGWindowOwnerPID as String] as? pid_t, owner == pid,
                  let layer = info[kCGWindowLayer as String] as? Int, layer == 0,
                  let b = info[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = b["X"], let y = b["Y"], let w = b["Width"], let h = b["Height"]
            else { continue }
            if abs(x - raw.minX) < 2, abs(y - raw.minY) < 2,
               abs(w - raw.width) < 2, abs(h - raw.height) < 2 {
                return info[kCGWindowNumber as String] as? CGWindowID
            }
        }
        return nil
    }

    /// Grow (positive delta) or shrink (negative) the tracked window along the given
    /// edge. AX origin is top-left, so changes toward top/left also move the origin;
    /// the opposite edge stays put: freeing space for the terminal on that side.
    func adjust(side: DockSide, by delta: CGFloat) {
        guard let window, var frame = Self.frame(of: window) else { return }
        switch side {
        case .bottom: frame.size.height += delta
        case .top: frame.origin.y -= delta; frame.size.height += delta
        case .left: frame.origin.x -= delta; frame.size.width += delta
        case .right: frame.size.width += delta
        }
        if let position = AXValueCreate(.cgPoint, &frame.origin) {
            AXUIElementSetAttributeValue(window, kAXPositionAttribute as CFString, position)
        }
        if let size = AXValueCreate(.cgSize, &frame.size) {
            AXUIElementSetAttributeValue(window, kAXSizeAttribute as CFString, size)
        }
    }

#if DEBUG
    /// Enter or leave the native fullscreen space, for the debug probes. Returns
    /// false when the write was rejected.
    @discardableResult
    func setFullScreen(_ on: Bool) -> Bool {
        guard let w = window else { return false }
        return AXUIElementSetAttributeValue(w, Self.fullScreen as CFString, on as CFTypeRef) == .success
    }
#endif

    /// True while the window sits in the Dock. Its frame is meaningless then,
    /// and the terminal must go with it.
    var isMinimized: Bool {
        window.map { Self.flag(kAXMinimizedAttribute, of: $0) } ?? false
    }

    /// The close button's rect in AX space (top-left origin): the same space
    /// CGEvent reports mouse locations in, so a click can be hit-tested directly.
    func closeButtonFrame() -> CGRect? { button(kAXCloseButtonAttribute).flatMap(Self.frame) }

    /// Same, for the yellow minimise button.
    func minimizeButtonFrame() -> CGRect? { button(kAXMinimizeButtonAttribute).flatMap(Self.frame) }

    private func button(_ attribute: String) -> AXUIElement? {
        window.flatMap { Self.value(attribute, of: $0) }.map { $0 as! AXUIElement }
    }

    /// Raise the tracked window in the global window order without activating
    /// Finder. Used to keep the pair together when the terminal is clicked: the
    /// window server has no cross-app grouping, so both have to be raised.
    func raise() {
        guard let w = window else { return }
        AXUIElementPerformAction(w, kAXRaiseAction as CFString)
    }

    /// Press the tracked window's close button (AX): closes the Finder window
    /// exactly like clicking the red button. In fullscreen the button answers yes and
    /// does nothing (measured), so there Finder is told to close it.
    func pressCloseButton() {
        if isFullScreen, let windowID { FinderBridge.close(windowID); return }
        guard let button = button(kAXCloseButtonAttribute) else { return }
        AXUIElementPerformAction(button, kAXPressAction as CFString)
    }

    /// AX reports top-left origin measured from the menu-bar screen; Cocoa is bottom-left.
    static func axToCocoa(_ r: CGRect) -> CGRect {
        let menuBarScreen = NSScreen.screens.first { $0.frame.origin == .zero } ?? NSScreen.main
        let h = menuBarScreen?.frame.height ?? 0
        return CGRect(x: r.origin.x, y: h - r.origin.y - r.size.height,
                      width: r.size.width, height: r.size.height)
    }

    private static let notes = [
        kAXMovedNotification, kAXResizedNotification,
        kAXTitleChangedNotification, kAXUIElementDestroyedNotification,
        kAXWindowMiniaturizedNotification, kAXWindowDeminiaturizedNotification,
    ]

    func startObserving() {
        guard observer == nil, let pid = Self.finder?.processIdentifier, let window else { return }

        let callback: AXObserverCallback = { _, _, notification, refcon in
            guard let refcon else { return }
            let me = Unmanaged<WindowTracker>.fromOpaque(refcon).takeUnretainedValue()
            let note = notification as String
            DispatchQueue.main.async {
                switch note {
                case kAXTitleChangedNotification: me.onFolderChange?()
                case kAXMainWindowChangedNotification: me.onMainWindowChange?()
                case kAXUIElementDestroyedNotification: me.onWindowClosed?()
                case kAXWindowMiniaturizedNotification,
                     kAXWindowDeminiaturizedNotification: me.onVisibilityChange?()
                default: me.onGeometryChange?()
                }
            }
        }

        var obs: AXObserver?
        guard AXObserverCreate(pid, callback, &obs) == .success, let obs else { return }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        observing = Self.notes.map { (window, $0) }
            + [(AXUIElementCreateApplication(pid), kAXMainWindowChangedNotification)]
        for (element, note) in observing {
            AXObserverAddNotification(obs, element, note as CFString, refcon)
        }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
        observer = obs
    }

    func stopObserving() {
        if let obs = observer {
            for (element, note) in observing {
                AXObserverRemoveNotification(obs, element, note as CFString)
            }
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .defaultMode)
        }
        observer = nil
        observing = []
    }
}
