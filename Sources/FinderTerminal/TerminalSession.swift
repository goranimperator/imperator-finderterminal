import AppKit
import Darwin
import SwiftTerm

/// Owns a single persistent shell running in a SwiftTerm view.
/// - Applies the Terminal.app theme.
/// - `cd(to:)` drives the shell into a folder (Finder -> terminal).
/// - Reports shell-initiated directory changes via `onDirChangeFromShell` (terminal -> Finder),
///   using OSC 7 which the system emits because we spawn with TERM_PROGRAM=Apple_Terminal.
final class TerminalSession: NSObject, LocalProcessTerminalViewDelegate {
    let view: LocalProcessTerminalView
    /// Held here because the view keeps only a weak reference to it.
    private let clipboardGuard: ClipboardGuard
    private var started = false

    /// The directory both sides currently agree on (normalized). Single source of
    /// truth that breaks the Finder<->terminal feedback loop: a change is only
    /// propagated when it differs from this.
    private(set) var currentDir: String?

    /// Called when the user `cd`s inside the shell. Receives a normalized path.
    var onDirChangeFromShell: ((String) -> Void)?

    /// Called when the shell ends by itself, after `exit` for one. Not after `terminate()`.
    var onExit: (() -> Void)?
    private var startedAt = Date.distantPast

    /// A `cd` we sent that the shell has not echoed back yet. The pre-spawned
    /// shell's first prompt still reports its spawn directory, and propagating
    /// that would drag Finder to the wrong folder for a moment. Bounded in time
    /// so a shell that never confirms cannot disable the reverse sync.
    private var awaiting: (dir: String, sentAt: Date)?

    /// Where Finder went while a program was running here. The shell gets it at its next
    /// prompt, and only the last one counts.
    private var pendingDir: String?

    /// This Mac's name when the shell started. The shell goes on using it in its folder reports,
    /// also after the Mac has moved to another network and got another name.
    private var hostName = ""

    /// A key was pressed here since the last prompt, so a line can be under way.
    private var lineStarted = false
    private var keyMonitor: Any?

    /// Whether the shell can put a line aside while we type a `cd`, and bring it back at the next
    /// prompt. Zsh can, but the key for it is the user's own setting: in vi mode Esc-q is
    /// something else, and the `cd` after it went wrong. So `askShell` asks a zsh of its own.
    private static var putsLinesAside = false

    private static let askShell: Void = {
        guard shell.hasSuffix("/zsh") else { return }
        let zsh = Process()
        zsh.executableURL = URL(filePath: shell)
        // With what it runs before a prompt: vi mode plugins can set their keys there. Yes is a
        // status of its own: a .zshrc can end the shell, or become another one, before this.
        zsh.arguments = ["-lic", """
            for f in precmd $precmd_functions; do (( $+functions[$f] )) && $f; done
            [[ $(bindkey '^[q') == *' push-line'* ]] && exit 86
            """]
        zsh.environment = environment
        zsh.currentDirectoryURL = .homeDirectory
        zsh.standardInput = FileHandle.nullDevice
        zsh.standardOutput = FileHandle.nullDevice
        zsh.standardError = FileHandle.nullDevice
        zsh.qualityOfService = .utility
        zsh.terminationHandler = { ended in
            let yes = ended.terminationReason == .exit && ended.terminationStatus == 86
            DispatchQueue.main.async { putsLinesAside = yes }
        }
        guard (try? zsh.run()) != nil else { return }
        // For a .zshrc that waits for something: end both. A plain terminate is ignored by an
        // interactive zsh.
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) {
            if zsh.isRunning { kill(-zsh.processIdentifier, SIGKILL) }
        }
    }()

    private static let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
    private static let environment: [String: String] = {
        var env = ProcessInfo.processInfo.environment
        env["TERM"] = "xterm-256color"
        // Makes /etc/zshrc source /etc/zshrc_Apple_Terminal, which emits OSC 7 on every prompt.
        env["TERM_PROGRAM"] = "Apple_Terminal"
        return env
    }()

    /// Fires when the program in the foreground ends. A shell that does not report its folder
    /// never announces a prompt, so this is the sign to look again.
    private var foregroundEnd: DispatchSourceProcess?

    override init() {
        view = LocalProcessTerminalView(frame: .zero)
        clipboardGuard = ClipboardGuard(for: view)
        super.init()
        view.processDelegate = self
        view.changeScrollback(10_000)
        applyTheme()
    }

    /// Signature of the theme last written to the view.
    private var appliedSignature: String?

    @discardableResult
    func applyTheme() -> TerminalTheme {
        let t = TerminalTheme.current()
        // Skip the write when nothing changed. `view.font` goes through
        // SwiftTerm's setter, which rebuilds the font set and calls
        // `selectNone()`, so an unconditional apply cleared the user's text
        // selection whenever any unrelated setting changed (the dock side, for
        // one), and `installColors` repainted for no reason.
        let signature = t.signature
        guard signature != appliedSignature else { return t }
        appliedSignature = signature

        // Opaque profile background: the panel's terminal plate paints the same
        // color behind the inset text area, so plate padding and text area read
        // as one seamless surface.
        view.nativeBackgroundColor = (t.background ?? .black).withAlphaComponent(1)
        if let fg = t.foreground { view.nativeForegroundColor = fg }
        if let cur = t.cursor { view.caretColor = cur }
        if let sel = t.selection { view.selectedTextBackgroundColor = sel }
        if t.ansi.count == 16 { view.installColors(t.ansi) }
        if view.font != t.font { view.font = t.font }
        if view.lineSpacing != t.lineHeight { view.lineSpacing = t.lineHeight }
        return t
    }

    var isStarted: Bool { started }

    func startIfNeeded(dir: String) {
        guard !started else { return }
        started = true
        startedAt = Date()
        currentDir = PathUtil.normalize(dir)
        hostName = PathUtil.hostName
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if let self, let window = event.window, window === view.window {
                lineStarted = true
                Self.askShell   // not before there is a line to save: it runs the user's .zshrc
            }
            return event
        }

        // -l: login shell so the user's PATH and rc files load, like Terminal.app.
        view.startProcess(executable: Self.shell, args: ["-l"],
                          environment: Self.environment.map { "\($0.key)=\($0.value)" },
                          execName: nil, currentDirectory: dir)
    }

    /// Finder -> terminal. Sends `cd` when the folder differs, and only while the shell is
    /// waiting for a command. Typed at any other time the text went into the program that was
    /// running: vim lost the line under the cursor and got `cd '...'` in its place.
    func cd(to rawPath: String) {
        guard started, let path = PathUtil.normalize(rawPath) else { return }
        pendingDir = path
        guard let current = currentDir, current != path else { sendPendingDir(); return }
        Task { [weak self] in
            // Finder names the folder itself where the shell came through a link to it. That is
            // no move, and a `cd` would cost the user the line they had started on.
            let same = await PathUtil.isSameFolder(path, current)
            guard let self, pendingDir == path else { return }
            if same, currentDir == current { pendingDir = nil }
            sendPendingDir()
        }
    }

    private func sendPendingDir() {
        guard started, let path = pendingDir else { return }
        guard path != currentDir, PathUtil.canBeTyped(path) else { pendingDir = nil; return }
        guard shellHasTerminal else { waitForShell(); return }
        pendingDir = nil
        currentDir = path
        awaiting = (path, Date())
        // A half-typed line must not end up in the `cd`. Where it cannot be put aside (Esc-q) it
        // is erased, from its end: Ctrl-U in bash takes only what is before the cursor.
        let aside = lineStarted && Self.putsLinesAside
        view.send(txt: (aside ? "\u{1B}q" : "\u{05}\u{15}") + "cd \(PathUtil.shellQuote(path))\r")
        lineStarted = aside
    }

    /// True while the shell itself has the terminal. A program it runs in the foreground takes
    /// the terminal over, in a process group of its own; a job in the background does not. A
    /// program started with `exec` replaces the shell and cannot be told from it.
    private var shellHasTerminal: Bool {
        let shell = view.process.shellPid
        return shell > 0 && tcgetpgrp(view.process.childfd) == shell
    }

    /// Look again when the program in the foreground has ended. The next prompt normally comes
    /// first (`hostCurrentDirectoryUpdate`); then there is nothing left to send here.
    private func waitForShell() {
        guard foregroundEnd == nil else { return }
        let program = tcgetpgrp(view.process.childfd)
        // Nothing has the terminal in the first moments of a new shell.
        guard program > 0 else { lookAgainSoon(); return }
        let end = DispatchSource.makeProcessSource(identifier: program, eventMask: .exit, queue: .main)
        end.setEventHandler { [weak self] in
            self?.stopWaitingForShell()
            self?.lookAgainSoon()
        }
        foregroundEnd = end
        end.activate()
    }

    private func stopWaitingForShell() {
        foregroundEnd?.cancel()
        foregroundEnd = nil
    }

    /// The shell needs a moment to take the terminal back.
    private func lookAgainSoon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in self?.sendPendingDir() }
    }

    /// Names of processes currently running under the shell (empty = idle prompt).
    ///
    /// Read straight from the kernel rather than by spawning `pgrep`: the spawn
    /// cost about 63 ms on the main thread on every close, and the same list
    /// takes about 6 microseconds this way. Background jobs are included, as
    /// they were with `pgrep -P`.
    func runningProcessNames() -> [String] {
        guard started, view.process.shellPid > 0 else { return [] }
        var pids = [pid_t](repeating: 0, count: 64)
        // The return value is a COUNT of pids, not a byte count. Reading it as
        // bytes yields an empty list, which would silently switch the
        // "something is still running" warning off.
        let count = proc_listchildpids(view.process.shellPid, &pids,
                                       Int32(pids.count * MemoryLayout<pid_t>.size))
        guard count > 0 else { return [] }
        return pids.prefix(Int(count)).filter { $0 > 0 }.map { child in
            var name = [CChar](repeating: 0, count: 256)
            proc_name(child, &name, UInt32(name.count))
            return String(decoding: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
        }
    }

    /// What an alert says about the programs that closing or quitting would end.
    static func warning(about programs: [String]) -> String {
        let names = Set(programs).sorted()
        return "This ends the running \(names.count == 1 ? "program" : "programs"): "
            + names.joined(separator: ", ") + "."
    }

    /// Kill the shell and everything under it, like closing a real terminal
    /// window: SIGHUP to the shell's process group.
    func terminate() {
        guard started else { return }
        let pid = view.process.shellPid
        if pid > 0 { kill(-pid, SIGHUP) }
        reset()
    }

    /// Back to the state before `startIfNeeded`.
    private func reset() {
        started = false
        currentDir = nil
        awaiting = nil
        pendingDir = nil
        lineStarted = false
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        stopWaitingForShell()
    }

    // MARK: LocalProcessTerminalViewDelegate

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        guard let directory,
              let path = PathUtil.folder(inReport: directory, from: [hostName, PathUtil.hostName])
        else { return }
        if let awaiting, Date().timeIntervalSince(awaiting.sentAt) < 2 {
            // Still catching up with our own cd: this prompt is stale.
            if path == awaiting.dir { self.awaiting = nil }
            return
        }
        awaiting = nil
        lineStarted = false
        if pendingDir != nil, shellHasTerminal {
            // The prompt after the program that was in the way. Finder has moved on since, so
            // the shell follows; the folder in this report is the old one, and sending it back
            // would undo the user's click.
            currentDir = path
            sendPendingDir()
            return
        }
        guard let before = currentDir, path != before else { return }
        currentDir = path
        Task { [weak self] in
            // Finder already shows it, under its other name.
            if await PathUtil.isSameFolder(path, before) { return }
            guard let self, currentDir == path else { return }
            onDirChangeFromShell?(path)
        }
    }

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        let endedByItself = started
        reset()     // allows a fresh spawn on next open
        // A shell that ends as soon as it starts has a fault to report, in .zshrc for one. What
        // it wrote has to stay on screen to be read.
        if endedByItself, Date().timeIntervalSince(startedAt) > 2 { onExit?() }
    }
}
