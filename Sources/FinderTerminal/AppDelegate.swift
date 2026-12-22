import AppKit
import ApplicationServices
import SwiftTerm
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var panel: MenuBarPanel!
    private let closeGuard = CloseGuard()
    private var mouseMonitors: [Any] = []
#if DEBUG
    private var devRemote: DevRemote?
#endif
    private var settingsWindow: NSWindow?
    private var lastSettingsFingerprint = ""
    private var terminateSignal: DispatchSourceSignal?

    /// At most one terminal per Finder window.
    private var terminals: [DockedTerminal] = [] {
        didSet { if terminals.isEmpty != oldValue.isEmpty { watchInput(!terminals.isEmpty) } }
    }
    /// Pre-spawned shell so the next open shows a ready prompt instantly.
    private var spareSession: TerminalSession?
    /// Terminals on their way to a window. Another press of the hotkey would send one more.
    private var opening = 0
    /// Room taken from windows whose terminal closed while they were fullscreen. macOS brings such
    /// a window back in the size it had before, and then it gets this back.
    private var owedRoom: [CGWindowID: DockedTerminal.TakenRoom] = [:]

    /// Quake fallback (no Accessibility): a single free-floating terminal.
    private var quakeSession: TerminalSession?
    private var quakePanel: TerminalPanel?
    private var quakeOpen = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Brandbook 18.1: force dark mode, override accent, set process name.
        NSApp.appearance = NSAppearance(named: .darkAqua)
        UserDefaults.standard.set(0, forKey: "AppleAccentColor")
        ProcessInfo.processInfo.processName = "Imperator FinderTerminal"

        // `make readme-screenshot` starts a second copy with --readme-screenshot.
        // It opens the panel, then the Settings window, prints each window's
        // number for `screencapture -l`, and sets up nothing else: no hotkey, no
        // terminal, no observers, no update check, no Accessibility prompt.
        if CommandLine.arguments.contains("--readme-screenshot") {
            setupStatusItem()
            setupPopover()
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self, let button = self.statusItem.button else { return }
                LaunchAtLogin.shared.refresh()
                self.panel.show(from: button)
                NSApp.activate(ignoringOtherApps: true)
                self.panel.makeKey()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                    print("panel-window \(self.panel.windowNumber)")
                    fflush(stdout)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                        self.panel.close()
                        self.showSettings()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                            if let window = self.settingsWindow {
                                print("settings-window \(window.windowNumber)")
                                fflush(stdout)
                            }
                        }
                    }
                }
            }
            return
        }

        // Bound every Accessibility call this process makes. Against an app that
        // has stopped responding, one AX read blocks for about 1.5 s by default
        // and 0.14 s with a 0.1 s limit (measured against a frozen test app), and
        // the event tap makes AX calls while every key and click on the machine
        // waits behind it. A read that times out just reports nothing.
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 0.15)

        setupStatusItem()
        setupPopover()
        UpdateChecker.shared.start()
        promptAccessibility()
        // A crash could have left a fullscreen space insetting its window.
        SpaceReservation.clearStaleFinderReservations()
        endOnSignal()

        // Live-apply settings changes (theme colors, font size, hotkey). The notification
        // comes on whichever thread wrote a default, to any defaults in the process, so
        // it can arrive off the main thread. The .main queue moves it there, and runs it
        // at once when it is posted on main.
        NotificationCenter.default.addObserver(
            forName: UserDefaults.didChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.settingsChanged() }
        }
        lastSettingsFingerprint = Self.settingsFingerprint()

        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(frontAppChanged(_:)),
            name: NSWorkspace.didActivateApplicationNotification, object: nil)

        // Swiping between spaces must not drag a fullscreen terminal along.
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(spaceChanged),
            name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)

        // Cmd-H in Finder takes its windows away, and so does a crash. Accessibility reports
        // neither.
        for name in [NSWorkspace.didHideApplicationNotification, NSWorkspace.didUnhideApplicationNotification,
                     NSWorkspace.didTerminateApplicationNotification] {
            NSWorkspace.shared.notificationCenter.addObserver(
                self, selector: #selector(appCameOrWent(_:)), name: name, object: nil)
        }

        // Coming forward must lift the Finder window with us, not just the panel.
        NotificationCenter.default.addObserver(
            self, selector: #selector(appBecameActive),
            name: NSApplication.didBecomeActiveNotification, object: nil)

        Hotkey.shared.start { [weak self] in self?.toggleTerminal() }

        // Catch every close route before Finder acts on it, so the warning can
        // veto the close and the window survives a Cancel.
        closeGuard.onCmdW = { [weak self] in
            // confirmClose handles both busy (ask) and idle (close immediately).
            // Two focus cases: Finder frontmost (its front window has a
            // terminal), or our own terminal panel focused: the panel steals
            // key focus on open, so Cmd-W usually lands here.
            guard let self, let t = self.cmdWTarget() else { return false }
            // Defer the alert flow out of event-tap processing.
            DispatchQueue.main.async { t.confirmClose() }
            return true
        }
        closeGuard.onCloseButtonClick = { [weak self] point in
            // A click on the red button of a guarded window: swallow it so the
            // window stays put, and ask instead.
            guard let self,
                  let t = self.terminals.first(where: { $0.ownsCloseButton(at: point) })
            else { return false }
            DispatchQueue.main.async { t.confirmClose() }
            return true
        }
        closeGuard.onMinimizeStart = { [weak self] point in
            guard let self else { return }
            // A click carries a location to hit-test; Cmd-M applies to whichever
            // Finder window is focused.
            if point != nil {
                for t in self.terminals {
                    if t.minimizeStarting(at: point) { break }
                }
            } else if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == WindowTracker.finderID,
                      let t = self.terminal(on: self.frontmostFinderWindowID()) {
                _ = t.minimizeStarting(at: nil)
            }
        }

        // Debug only, deliberately: DevRemote takes commands from any process on
        // the machine, and this app holds Accessibility, Automation and Input
        // Monitoring grants. Shipping it would hand those grants to callers that
        // never earned them.
#if DEBUG
        devRemote = DevRemote(
            onToggle: { [weak self] in self?.toggleTerminal() },
            onSnapshot: { [weak self] path in self?.devSnapshot(to: path) },
            onExec: { [weak self] cmd in (self?.frontTerminal?.session ?? self?.quakeSession)?.view.send(txt: cmd + "\r") },
            onProbe: { [weak self] cmd in self?.devProbe(cmd) }
        )
#endif

        refillSpare()
    }

    /// Quitting ends every shell, so ask first when something still runs in one.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let sessions = terminals.map(\.session) + [quakeSession].compactMap { $0 }
        let programs = sessions.flatMap { $0.runningProcessNames() }
        guard !programs.isEmpty else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "Quit Imperator FinderTerminal?"
        alert.informativeText = TerminalSession.warning(about: programs)
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) { endTerminals() }

    /// `killall`, which `make install` uses, ends an app without telling it. Catch the signal, so
    /// that the windows get their size back. Nothing is asked: the sender does not wait for an
    /// answer. The handler does nothing, but it has to be there: a signal that is ignored instead
    /// is ignored by the shells too, and then `kill` ends nothing in a terminal.
    private func endOnSignal() {
        signal(SIGTERM, doNothing)
        let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .global())
        source.setEventHandler { @Sendable [weak self] in
            DispatchQueue.main.async {
                self?.endTerminals()
                exit(0)
            }
            sleep(2)    // a main thread that hangs does not keep the app alive
            _exit(1)
        }
        source.resume()
        terminateSignal = source
    }

    /// Give the windows their space back AND kill every shell we spawned: otherwise quitting
    /// leaves orphaned login shells behind for good.
    private func endTerminals() {
        terminals.forEach { $0.restoreWindow() }
        terminals.forEach { $0.session.terminate() }
        spareSession?.terminate()
        quakeSession?.terminate()
    }

    /// The tap sees every key and click on this Mac, and the monitors every drag. They run only
    /// while there is a terminal for them to look after.
    private func watchInput(_ on: Bool) {
        mouseMonitors.forEach(NSEvent.removeMonitor)
        mouseMonitors = []
        guard on else { closeGuard.stop(); return }
        closeGuard.start()
        // Mouse-riding drag follow + z-order upkeep, fanned out to every terminal.
        mouseMonitors = [
            NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown], handler: { [weak self] _ in
                self?.terminals.forEach { $0.armDrag() }
            }),
            NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDragged], handler: { [weak self] _ in
                self?.terminals.forEach { $0.predictDragPosition() }
            }),
            NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseUp], handler: { [weak self] _ in
                self?.terminals.forEach { $0.settleDrag() }
            }),
        ].compactMap { $0 }
    }

    // MARK: Toggle / open

    @objc private func toggleTerminal() {
        guard WindowTracker.isTrusted else { toggleQuake(); return }
        guard opening == 0 else { return }
        retireQuake()
        if toggleOnFrontWindow() { return }
        // AX can be transiently slow: ask once more before opening a new window.
        opening += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self else { return }
            opening -= 1
            if toggleOnFrontWindow() { return }
            devLog("no window to dock to -> opening new window")
            openWindow(for: readySession())
        }
    }

    /// Close the front Finder window's terminal, or open one there. False when there is no
    /// window, or none with room for a terminal.
    private func toggleOnFrontWindow() -> Bool {
        let front = WindowTracker()
        guard front.attachToFrontWindow() != nil else { return false }
        if let t = terminal(on: front.windowID) { t.requestClose(); return true }
        return dock(readySession(), to: front)
    }

    private func terminal(on window: CGWindowID?) -> DockedTerminal? {
        terminals.first { $0.windowID == window }
    }

    private func frontmostFinderWindowID() -> CGWindowID? {
        let front = WindowTracker()
        front.attachToFrontWindow()
        return front.windowID
    }

    /// The terminal a Cmd-W press is aimed at, if any.
    private func cmdWTarget() -> DockedTerminal? {
        switch NSWorkspace.shared.frontmostApplication?.bundleIdentifier {
        case WindowTracker.finderID:
            // With several tabs this closes one of them, which Finder does best itself.
            guard let t = terminal(on: frontmostFinderWindowID()), !t.hasTabs else { return nil }
            return t
        case Bundle.main.bundleIdentifier:
            guard let panel = NSApp.keyWindow as? TerminalPanel else { return nil }
            return terminals.first { $0.panel === panel }
        default:
            return nil
        }
    }

#if DEBUG
    /// The terminal `DevRemote`'s commands are for. Debug builds only, like it.
    private var frontTerminal: DockedTerminal? {
        terminal(on: frontmostFinderWindowID()) ?? terminals.first
    }
#endif

    /// Dock `session` to the window `tracker` is attached to. False when that window has a
    /// terminal already, or no room for one.
    private func dock(_ session: TerminalSession, to tracker: WindowTracker) -> Bool {
        guard terminal(on: tracker.windowID) == nil,
              let t = DockedTerminal(session: session, side: AppSettings.position, tracker: tracker)
        else { return false }
        terminals.append(t)
        t.onFinished = { [weak self] finished in
            self?.terminals.removeAll { $0 === finished }
        }
        t.hasTerminal = { [weak self] in self?.terminal(on: $0) != nil }
        t.onOwesRoom = { [weak self] in self?.owedRoom[$0] = $1 }
        if t.reservedSpace != nil { t.preFullScreen = owedRoom.removeValue(forKey: t.windowID) }
        t.onWantsNewWindow = { [weak self] session, folder in
            self?.openWindow(for: session, at: folder)
        }
        if session === spareSession { spareSession = nil }
        refillSpare()
        return true
    }

    /// Give `session` a Finder window of its own, on `folder` or the home folder.
    private func openWindow(for session: TerminalSession, at folder: String? = nil) {
        opening += 1
        FinderBridge.openNewWindow(at: folder) { [weak self] id in
            self?.dock(session, toNewWindow: id)
        }
    }

    /// Finder has made the window by now, but from a fullscreen space macOS first slides over to
    /// it. That takes about a second, and the terminal would come up on the space we are leaving.
    private func dock(_ session: TerminalSession, toNewWindow id: CGWindowID?, triesLeft: Int = 40) {
        let new = WindowTracker()
        if let id, triesLeft > 0, !WindowTracker.isOnScreen(windowID: id) || new.attach(windowID: id) == nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                self?.dock(session, toNewWindow: id, triesLeft: triesLeft - 1)
            }
            return
        }
        opening -= 1
        if dock(session, to: new) || session === spareSession { return }
        // No window for a shell that has to live on. It comes up in the panel that needs none,
        // and the next press docks it from there.
        guard quakeSession == nil else { session.terminate(); return }
        quakeSession = session
        toggleQuake()
    }

    /// The shell for the next terminal. It stays the spare one until it is docked.
    private func readySession() -> TerminalSession {
        let s = spareSession ?? TerminalSession()
        spareSession = s
        // No Apple event here: the folder is resolved off the main thread by
        // `DockedTerminal`, which `cd`s into it once the answer arrives. Asking
        // Finder from this spot cost a 30-35 ms main-thread block, and the dock
        // asked again right after.
        s.startIfNeeded(dir: NSHomeDirectory())
        return s
    }

    private func refillSpare() {
        guard spareSession == nil else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, self.spareSession == nil else { return }
            let s = TerminalSession()
            s.startIfNeeded(dir: NSHomeDirectory())
            self.spareSession = s
        }
    }

    // MARK: Quake fallback (no Accessibility)

    private func toggleQuake() {
        if quakeOpen {
            quakePanel?.hide()
            quakeOpen = false
            return
        }
        let session = quakeSession ?? TerminalSession()
        quakeSession = session
        let firstStart = !session.isStarted
        session.startIfNeeded(dir: NSHomeDirectory())
        if firstStart {
            // The shell used to start in the front folder; now it starts at once and
            // moves there when Finder answers, so opening never waits on Finder.
            FinderBridge.folder(of: nil) { [weak session] path in
                if let path { session?.cd(to: path) }
            }
        }
        session.onExit = { [weak self] in
            self?.quakePanel?.hide()
            self?.quakeOpen = false
        }
        let panel = quakePanel ?? TerminalPanel(terminal: session.view)
        quakePanel = panel
        panel.applyTheme(session.applyTheme())
        panel.show(at: TerminalPanel.quakeFrame())
        quakeOpen = true
    }

    /// Accessibility was granted after this panel had been used. Its shell becomes the next one
    /// to be docked, so nothing that runs in it is lost.
    private func retireQuake() {
        guard let session = quakeSession else { return }
        quakePanel?.orderOut(nil)
        quakePanel = nil
        quakeSession = nil
        quakeOpen = false
        spareSession?.terminate()
        spareSession = session
    }

    // MARK: Global event fan-out

    @objc private func frontAppChanged(_: Notification) {
        // The window that was clicked rises asynchronously; a single re-assert
        // can land before it has, which pins the panel *below* whatever was on
        // top. Repeat across the transition.
        terminals.forEach { $0.redock() }
        for delay in [0.0, 0.1, 0.3] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.terminals.forEach { $0.reassertOrder() }
            }
        }
    }

    @objc private func appBecameActive() {
        guard let panel = NSApp.keyWindow as? TerminalPanel,
              let t = terminals.first(where: { $0.panel === panel }) else { return }
        t.raiseWithWindow()
    }

    @objc private func spaceChanged() {
        terminals.forEach { $0.spaceChanged() }
        payBackRoom()
    }

    /// Give the windows that have left fullscreen the room their terminals took before it. Finder
    /// can be some milliseconds late to list such a window after the space has changed.
    private func payBackRoom(looksLeft: Int = 4) {
        for (id, room) in owedRoom where SpaceReservation.fullScreenSpace(of: id) == nil {
            let window = WindowTracker()
            if window.attach(windowID: id) != nil, window.fullScreenState == false {
                window.adjust(side: room.side, by: room.shrink)
            } else if looksLeft > 0 {
                continue
            }
            owedRoom[id] = nil      // paid, or closed, or behind another tab
        }
        guard !owedRoom.isEmpty, looksLeft > 0 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.payBackRoom(looksLeft: looksLeft - 1)
        }
    }

    @objc private func appCameOrWent(_ note: Notification) {
        let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        guard app?.bundleIdentifier == WindowTracker.finderID else { return }
        if note.name == NSWorkspace.didTerminateApplicationNotification {
            terminals.forEach { $0.finderQuit() }
            return
        }
        // The windows come back a moment after the notification (up to 50 ms, measured).
        for delay in [0.0, 0.1, 0.3] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.terminals.forEach { $0.updatePanelVisibility() }
            }
        }
    }

    private func promptAccessibility() {
        // The value of kAXTrustedCheckOptionPrompt. Swift 6 rejects reading that
        // imported C global as shared mutable state, so the key is spelled out.
        _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    }

    // MARK: Settings

    private static func settingsFingerprint() -> String {
        let d = UserDefaults.standard
        let keys = [AppSettings.themeKey, AppSettings.positionKey, AppSettings.fontSizeKey,
                    AppSettings.hotkeyKeyCodeKey, AppSettings.hotkeyModifiersKey,
                    AppSettings.hideInMissionControlKey]
            .map { d.string(forKey: $0) ?? String(d.double(forKey: $0)) }
        let themes = d.data(forKey: AppSettings.customThemesKey)?.hashValue ?? 0
        return keys.joined(separator: "|") + "|\(themes)"
    }

    private func settingsChanged() {
        let fp = Self.settingsFingerprint()
        guard fp != lastSettingsFingerprint else { return }
        lastSettingsFingerprint = fp
        terminals.forEach { $0.applyTheme() }
        if let quakeSession, let quakePanel {
            quakePanel.applyTheme(quakeSession.applyTheme())
        }
        Hotkey.shared.register()
        // Position applies to every open terminal, not just the next one.
        let side = AppSettings.position
        terminals.forEach { $0.changeSide(to: side) }
        // Mission Control visibility, likewise: live, not next-launch.
        terminals.forEach { $0.panel.refreshCollectionBehavior() }
        quakePanel?.refreshCollectionBehavior()
    }

    // Real settings window, same pattern as Imperator Dock Folders' main window.
    func showSettings() {
        if let w = settingsWindow, w.isVisible {
            w.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let win = settingsWindow ?? {
            // Height is set from the content's measured height (see below); this
            // is only the size before the first layout pass. Width is fixed:
            // single column.
            // Brandbook 6.4: a Settings window is a fixed size and scrolls; the
            // user does not resize it. The height still follows the content.
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 400),
                             styleMask: [.titled, .closable, .miniaturizable],
                             backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            // Just above the floating terminal panel: settings must never end up behind it.
            w.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue + 1)
            w.title = "Imperator FinderTerminal Settings"
            // Where the user left it, or in the middle the first time.
            if !w.setFrameUsingName("SettingsWindow") { w.center() }
            w.setFrameAutosaveName("SettingsWindow")
            return w
        }()
        // Fit the window to the content instead of a hand-tuned constant: no
        // wasted space below the last row, and no scrollbar until the accordions
        // grow past the screen.
        win.contentView = NSHostingView(rootView: SettingsView { [weak win] height in
            guard let win else { return }
            let limit = (win.screen ?? NSScreen.main)?.visibleFrame.height ?? 900
            let wanted = min(height.rounded(), limit - 40)
            guard abs(win.contentLayoutRect.height - wanted) > 1 else { return }
            let topLeft = NSPoint(x: win.frame.minX, y: win.frame.maxY)
            win.setContentSize(NSSize(width: 420, height: wanted))
            win.setFrameTopLeftPoint(topLeft)
            devLog("settings: content=\(height.rounded()) window=\(win.contentLayoutRect.height) "
                   + "limit=\(limit - 40) scrollbar=\(height.rounded() > wanted)")
        })
        win.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow = win
    }

    // MARK: Menu bar + popover + about

    // Brandbook 8.1 + 18.1: square status item, template icon, click opens the panel.
    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            // Drawn, not an SF Symbol: the same frame as WidgetClock and HotCorners
            // with a ">_" prompt inside, so the three share one silhouette.
            button.image = StatusItemIcon.make()
            button.imagePosition = .imageOnly
            button.action = #selector(togglePopover)
            button.target = self
        }
    }

    // Brandbook 6.1 / 18.1: 340pt transient menu bar panel with SwiftUI content.
    // Drawn as an NSPanel rather than an NSPopover so the corner can be the
    // measured macOS 27 window radius -- see MenuBarPanel.
    private func setupPopover() {
        panel = MenuBarPanel(
            content: PopoverContentView(
                onShowAbout: { [weak self] in
                    self?.panel.close()
                    self?.showAbout()
                },
                onShowSettings: { [weak self] in
                    self?.panel.close()
                    self?.showSettings()
                }
            ),
            width: 340
        )
    }

    // Brandbook 10.2: About panel -- standalone NSPanel, 300x260, transparent title bar.
    private var aboutPanel: NSPanel?

    private func showAbout() {
        if aboutPanel == nil {
            let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 300, height: 260),
                                styleMask: [.titled, .closable, .fullSizeContentView],
                                backing: .buffered, defer: false)
            panel.titlebarAppearsTransparent = true
            panel.titleVisibility = .hidden
            panel.isMovableByWindowBackground = true
            panel.isReleasedWhenClosed = false
            panel.contentViewController = NSHostingController(rootView: AboutView())
            aboutPanel = panel
        }
        // True screen center on every open (center() sits high, near the menu
        // bar). Compute from the fixed content size: the live frame is not
        // laid out yet on the first open and reads as zero.
        if let panel = aboutPanel, let screen = NSScreen.main {
            let f = screen.frame
            let size = panel.frameRect(forContentRect: NSRect(x: 0, y: 0, width: 300, height: 260)).size
            panel.setFrame(NSRect(x: f.midX - size.width / 2, y: f.midY - size.height / 2,
                                  width: size.width, height: size.height), display: false)
        }
        aboutPanel?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func togglePopover() {
        guard let button = statusItem.button else { return }
        if panel.isShown {
            panel.close()
        } else {
            LaunchAtLogin.shared.refresh()
            panel.show(from: button)
            // Active and key, or AppKit draws the switches in their inactive grey and
            // Escape goes to the app in front (brandbook 6.1).
            NSApp.activate(ignoringOtherApps: true)
            panel.makeKey()
        }
    }

    // MARK: Dev verification

#if DEBUG
    /// Dev: "state" logs the frontmost Finder window; "fs"/"nofs" flips its
    /// fullscreen state (headless green button) so docking can be verified
    /// without keyboard access.
    private func devProbe(_ cmd: String) {
        let t = WindowTracker()
        guard t.attachToFrontWindow() != nil else { devLog("probe: no window"); return }
        switch cmd {
        case "fs": devLog("probe: fs accepted=\(t.setFullScreen(true))")
        case "nofs": devLog("probe: nofs accepted=\(t.setFullScreen(false))")
        case let c where c.hasPrefix("alert "):
            // Answer the sheet as the user would, to verify both outcomes.
            guard let terminal = frontTerminal,
                  let sheet = terminal.panel.attachedSheet else { devLog("probe: no sheet"); return }
            let terminate = c.hasSuffix("terminate")
            devLog("probe: answering sheet -> \(terminate ? "Terminate" : "Cancel")")
            terminal.panel.endSheet(sheet,
                returnCode: terminate ? .alertFirstButtonReturn : .alertSecondButtonReturn)
        case "closebtn":
            // Log the close-button rect and click it, to exercise the guard.
            devLog("probe: closeButton=\(t.closeButtonFrame().map(NSStringFromRect) ?? "nil")")
            guard let rect = t.closeButtonFrame() else { return }
            let source = CGEventSource(stateID: .hidSystemState)
            let mid = CGPoint(x: rect.midX, y: rect.midY)
            for kind in [CGEventType.mouseMoved, .leftMouseDown, .leftMouseUp] {
                CGEvent(mouseEventSource: source, mouseType: kind,
                        mouseCursorPosition: mid, mouseButton: .left)?.post(tap: .cghidEventTap)
            }
        case let c where c.hasPrefix("pos "):
            // Same write the popover radios do, so the live-apply path is exercised.
            UserDefaults.standard.set(String(c.dropFirst(4)), forKey: AppSettings.positionKey)
            devLog("probe: position -> \(AppSettings.position.rawValue)")
        case "settings":
            showSettings()
        case "menubar":
            // The panel hides itself when the app deactivates, so a probe fired
            // from another app has to bring this one forward the way a click on
            // the status item does.
            NSApp.activate(ignoringOtherApps: true)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                self?.togglePopover()
            }
        case let c where c.hasPrefix("mc "):
            // In-process write, like the Settings toggle: an external `defaults
            // write` does not reliably post UserDefaults.didChangeNotification.
            UserDefaults.standard.set(c.hasSuffix("on"), forKey: AppSettings.hideInMissionControlKey)
            devLog("probe: hideInMissionControl -> \(AppSettings.hideInMissionControl)")
        case let c where c.hasPrefix("outer "):
            // Replay an outer-edge drag: N events of the given per-event delta.
            let parts = c.split(separator: " ")
            let delta = CGFloat(Double(parts.count > 1 ? parts[1] : "8") ?? 8)
            let count = Int(parts.count > 2 ? parts[2] : "10") ?? 10
            guard let terminal = frontTerminal else { devLog("probe: no terminal"); return }
            for _ in 0..<count { terminal.devOuterDrag(delta) }
            devLog("probe: outer \(count)x\(delta)")
        case let c where c.hasPrefix("drag "):
            // Replay a splitter drag: N events of the given per-event delta.
            let parts = c.split(separator: " ")
            let delta = CGFloat(Double(parts.count > 1 ? parts[1] : "8") ?? 8)
            let count = Int(parts.count > 2 ? parts[2] : "10") ?? 10
            guard let terminal = frontTerminal else { devLog("probe: no terminal"); return }
            for _ in 0..<count { terminal.devSplitterDrag(delta) }
            devLog("probe: dragged \(count)x\(delta) -> fullScreen=\(t.isFullScreen) "
                   + "frame=\(t.currentFrame().map(NSStringFromRect) ?? "nil")")
        default:
            devLog("probe: fullScreen=\(t.isFullScreen) frame=\(t.currentFrame().map(NSStringFromRect) ?? "nil") "
                   + "winNum=\(t.windowID.map(String.init) ?? "nil") terminals=\(terminals.count)")
        }
    }

    /// Write the frontmost terminal's rendered content + geometry state.
    private func devSnapshot(to path: String) {
        let t = frontTerminal
        var meta: [String: Any] = [
            "terminalCount": terminals.count,
            "quakeOpen": quakeOpen,
        ]
        if let t {
            meta["shrunkBy"] = t.shrunkBy
            meta["panelFrame"] = NSStringFromRect(t.panel.frame)
            meta["panelVisible"] = t.panel.isShown
            meta["chromeColor"] = t.panel.debugChromeColor
            meta["font"] = "\(t.session.view.font.fontName) \(t.session.view.font.pointSize)"
            meta["lineSpacing"] = t.session.view.lineSpacing
            meta["sheetUp"] = t.panel.attachedSheet != nil
            meta["collectionBehavior"] = t.panel.collectionBehavior.rawValue
        }
        if let data = try? JSONSerialization.data(withJSONObject: meta, options: [.sortedKeys]) {
            try? data.write(to: URL(filePath: path + ".json", directoryHint: .checkFileSystem))
        }
        guard let v = t?.panel.contentView,
              let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?
            .write(to: URL(filePath: path + ".png", directoryHint: .checkFileSystem))
    }
#endif
}

/// The handler for SIGTERM. A signal comes on any thread.
nonisolated private func doNothing(_ signal: Int32) {}

/// Append a line to the dev decision log. No-op in a release build: a shipped
/// app has no business writing a trace of the user's folders to /tmp.
func devLog(_ text: @autoclosure () -> String) {
#if DEBUG
    let line = text() + "\n"
    let url = URL(filePath: "/tmp/ft-dock.log", directoryHint: .checkFileSystem)
    if let h = try? FileHandle(forWritingTo: url) {
        h.seekToEndOfFile()
        h.write(line.data(using: .utf8)!)
        try? h.close()
    } else {
        try? line.write(to: url, atomically: true, encoding: .utf8)
    }
#endif
}
