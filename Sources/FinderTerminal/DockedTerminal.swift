import AppKit
import SwiftUI

/// One terminal docked to one Finder window: owns its shell session, panel,
/// AX tracker and all geometry state. AppDelegate holds one of these per
/// Finder window and fans global events (mouse, app activation) out to them.
@MainActor
final class DockedTerminal {
    /// The Finder window, and of its tabs the one that is shown.
    private(set) var windowID: CGWindowID
    let session: TerminalSession
    let panel: TerminalPanel
    private let tracker: WindowTracker

    /// How much extent this terminal took from the Finder window, to be handed
    /// back on close. Signed: the splitter can hand back more than we borrowed.
    private(set) var shrunkBy: CGFloat = 0
    /// Whether a terminal is docked to this window right now. Deliberately not
    /// derived from `shrunkBy`: the outer edge resizes the terminal without
    /// touching Finder, so after growing the terminal downward and then dragging
    /// its top edge down, the debt passes zero while the dock is very much alive.
    /// `shrunkBy > 0` as the docked test undocked it at that crossing: the panel
    /// froze on screen and the Finder window grew straight over it.
    private var docked = false
    private var terminalHeight: CGFloat = 0
    private var side: DockSide
    private var lastBodyRect = CGRect.zero
    private var displayLink: CADisplayLink?
    private var dragBase: (finder: CGRect, mouse: CGPoint)?
    /// Snapshot taken at mouseDown, before anything moves: the only moment
    /// the window frame and mouse position pair exactly.
    private var pendingDragAnchor: (finder: CGRect, mouse: CGPoint)?
    /// A poll for the new fullscreen space is in flight.
    private var adoptingFullScreen = false
    /// The user is dragging the splitter (or the outer edge) right now.
    private var splitterDragging = false
    /// When the last AX geometry notification arrived: gates the follow poll.
    private var lastGeometryEvent = Date.distantPast
    /// The two edges being dragged. Drags only add up here; the display tick applies them.
    private var splitter = EdgeDrag()
    private var outerEdge = EdgeDrag()
    /// What a terminal of `height` on `side` has taken from its window. Zero or less when the
    /// splitter has handed Finder more than that.
    struct TakenRoom { let side: DockSide, shrink, height: CGFloat }
    /// The dock from before the window went fullscreen: the frame macOS restores on the way
    /// out still has this shrink applied.
    var preFullScreen: TakenRoom?
    /// Fullscreen space we reserved a strip in. A fullscreen space drops every
    /// AX resize, so room is freed by insetting the space's layout instead:
    /// the window stays in its real fullscreen space, just smaller.
    private(set) var reservedSpace: UInt64?

    /// Called when this terminal is done, however it ended.
    var onFinished: ((DockedTerminal) -> Void)?
    /// It ended in fullscreen, where its window cannot get this room back.
    var onOwesRoom: ((CGWindowID, TakenRoom) -> Void)?
    /// Cancel path of the post-close alert: give this session a new window, on
    /// the folder it was showing.
    var onWantsNewWindow: ((TerminalSession, String?) -> Void)?
    /// Whether that window has a terminal of its own.
    var hasTerminal: ((CGWindowID) -> Bool)?

    /// Docks to the window `tracker` is attached to. The caller has made sure that it has no
    /// terminal yet: a second one would take its room from the same window. Fails (nil) if no
    /// room could be freed.
    init?(session: TerminalSession, side: DockSide, tracker: WindowTracker) {
        guard let id = tracker.windowID, let f0 = tracker.currentFrame() else { return nil }
        self.session = session
        self.side = side
        self.tracker = tracker
        windowID = id
        panel = TerminalPanel(terminal: session.view)
        panel.side = side

        if let space = SpaceReservation.fullScreenSpace(of: id) {
            guard reserveStrip(TerminalPanel.defaultHeight, in: space, from: f0) else { return nil }
        } else {
            guard makeRoom(from: f0) else { return nil }
        }
        docked = true
        panel.setOverlay(reservedSpace != nil)

        panel.applyTheme(session.applyTheme())
        // The shell is already running (the spare session) or starts in $HOME;
        // the folder follows when Finder answers, so the open waits for neither.
        session.startIfNeeded(dir: NSHomeDirectory())
        syncFolder()

        wireCallbacks()
        if let frame = tracker.currentFrame() {
            panel.show(at: bodyRect(finder: frame), takeFocus: AppSettings.focusTerminalOnOpen)
            lastBodyRect = bodyRect(finder: frame)
            lastFinderFrame = frame
        }
        tracker.startObserving()
        reassertOrder()
        startFollowing()
    }

    private func wireCallbacks() {
        tracker.onGeometryChange = { [weak self] in
            guard let self else { return }
            self.lastGeometryEvent = Date()
            self.wake()
            self.followFullScreen()    // a fullscreen transition arrives as a resize
            // A splitter drag moves the window through us, not the other way
            // round: prediction there would fight our own resize.
            if self.splitterDragging {
                self.dragBase = nil
            } else if NSEvent.pressedMouseButtons & 1 != 0, let f = self.tracker.currentFrame() {
                if let base = self.dragBase {
                    // Size change = a resize, not a move: prediction would
                    // misplace the panel: fall back to display-link polling.
                    if base.finder.size != f.size { self.dragBase = nil }
                } else {
                    // A drag is confirmed (the window actually moved). Anchor
                    // on the exact mouseDown pairing when we have it; the AX
                    // frame here is a frame stale against the fresh mouse and
                    // would bake in a constant offset.
                    self.dragBase = self.pendingDragAnchor ?? (f, NSEvent.mouseLocation)
                }
            } else {
                self.dragBase = nil
            }
            self.redock()
            // Not for every step of a drag: the mouse-up handler does it when the drag ends.
            if NSEvent.pressedMouseButtons & 1 == 0 { self.reassertOrder() }
        }
        // The title changed: Finder navigated.
        tracker.onFolderChange = { [weak self] in self?.syncFolder() }
        tracker.onWindowClosed = { [weak self] in
            self?.windowWasClosed()
        }
        tracker.onVisibilityChange = { [weak self] in
            self?.updatePanelVisibility()
        }
        tracker.onMainWindowChange = { [weak self] in
            self?.followTab()
            // The tab takes its place on screen up to 17 ms after this (measured).
            for delay in [0.1, 0.3] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                    self?.updatePanelVisibility()
                }
            }
        }
        // Clicking the panel raises only the panel; bring its window along. The folder is asked
        // for here too: Finder reports a new title, and A/src and B/src have the same one.
        panel.onBecomeKey = { [weak self] in
            self?.raiseWithWindow()
            self?.syncFolder()
        }
        // cd in this shell steers its own window.
        session.onDirChangeFromShell = { [weak self] path in
            guard let self else { return }
            FinderBridge.navigate(windowID, to: path)
        }
        session.onExit = { [weak self] in self?.finish() }
        // A resize per mouse event means an AX (or space) write per event, which Finder
        // cannot keep up with: the deltas pile into visible lag. One per display tick is enough.
        panel.onResizeDrag = { [weak self] delta in
            guard let self, self.docked else { return }
            self.splitterDragging = true
            self.splitter.add(delta)
            self.wake()
        }
        panel.onBottomResizeDrag = { [weak self] delta in
            guard let self, self.docked else { return }
            self.splitterDragging = true
            // Mirrored in a fullscreen space, where this edge is the screen's.
            self.outerEdge.add(self.reservedSpace == nil ? delta : -delta)
            self.wake()
        }
    }

    /// The folder Finder showed when we last asked. The shell can be in another one, since some
    /// folders cannot be shown in Finder. So the shell moves only when this one changes.
    private var finderFolder: String?

    /// Take the shell to the folder its window shows.
    private func syncFolder() {
        let window = windowID
        FinderBridge.folder(of: window) { [weak self] path in
            guard let self, let path, window == windowID, path != finderFolder else { return }
            finderFolder = path
            session.cd(to: path)
        }
    }

    /// Finder makes a window of every tab and shows one of them. The terminal belongs to the
    /// window they share, so it goes along to the tab that came forward. False when what is in
    /// front is no tab of ours. `left`: the tab it was on has closed, and these windows were there
    /// then. The last tab shows no tab bar, but a window that opened later is not one of ours.
    @discardableResult
    private func followTab(left: Set<CGWindowID>? = nil) -> Bool {
        let front = WindowTracker()
        guard docked, let f = front.attachToFrontWindow(), let id = front.windowID, id != windowID,
              f == lastFinderFrame, left?.contains(id) ?? front.hasTabs, hasTerminal?(id) != true
        else { return false }
        devLog("tab \(windowID) -> \(id)")
        tracker.move(to: front)
        windowID = id
        finderFolder = nil
        syncFolder()
        redock()
        return true
    }

    /// Finder closes only the tab in front when there are several, and the terminal goes on to
    /// the next one.
    var hasTabs: Bool { tracker.hasTabs }

    /// Resize by what the edges have moved since the last tick. False when neither has.
    private func applyResizeDrag() -> Bool {
        guard docked, splitter.moved || outerEdge.moved, let f = tracker.currentFrame() else { return false }
        let smallest = TerminalPanel.minTerminalHeight
        // What Finder can still give before it is down to its own smallest size.
        let largest = terminalHeight + max(0, (side.isVertical ? f.width : f.height) - 300)

        // The splitter trades extent with the Finder window, or with the reserved strip when it
        // is fullscreen.
        if let height = splitter.extent(from: terminalHeight, atLeast: smallest, atMost: largest) {
            if let space = reservedSpace {
                reserveStrip(height, in: space, from: f, live: true)
            } else {
                tracker.adjust(side: side, by: terminalHeight - height)
                shrunkBy += height - terminalHeight
                terminalHeight = height
                redock()
            }
        }
        // The outer edge is the terminal's own size. In a fullscreen space it is the screen
        // edge, so the strip changes instead.
        if let space = reservedSpace {
            if let height = outerEdge.extent(from: terminalHeight, atLeast: smallest, atMost: largest) {
                reserveStrip(height, in: space, from: f, live: true)
            }
        } else if let height = outerEdge.extent(from: terminalHeight, atLeast: smallest, atMost: .infinity) {
            terminalHeight = height
            redock()
        }
        return true
    }

    /// The edge was let go: take the last of the movement and leave nothing for the next drag.
    private func endResizeDrag() {
        _ = applyResizeDrag()
        splitter = EdgeDrag()
        outerEdge = EdgeDrag()
        splitterDragging = false
    }

    /// Inset the fullscreen space's layout by `height` + gap, so its window is
    /// laid out short of the docked edge and the terminal fits in the strip.
    /// `live` = called from a drag: no frame-settle poll and no logging, both of
    /// which would stall the main thread on every mouse event.
    @discardableResult
    private func reserveStrip(_ height: CGFloat, in space: UInt64, from f: CGRect,
                              live: Bool = false) -> Bool {
        // Whole points only: a fractional reservation makes the window server
        // tear the fullscreen space down (measured: trackpad deltas are
        // fractional, which is why only real drags hit it).
        let strip = (height + TerminalPanel.gap).rounded()
        guard SpaceReservation.reserve(strip, side: side, space: space) else {
            devLog("reserveStrip: space \(space) refused \(strip)pt")
            return false
        }
        reservedSpace = space
        terminalHeight = strip - TerminalPanel.gap
        shrunkBy = strip
        if !live {
            let got = tracker.settledFrame(after: f) ?? f
            devLog("reserveStrip: \(strip)pt in space \(space) -> window \(NSStringFromRect(got))")
        }
        lastBodyRect = .zero
        redock()
        return true
    }

    /// Take the strip when the window has gone fullscreen, and dock the ordinary way when it has
    /// come back. Asked when its size changes and again when the space does: a transition reports
    /// its size only once, and in 1 of 24 the terminal missed that and stayed below the screen.
    private func followFullScreen() {
        switch tracker.fullScreenState {
        case true?: adoptFullScreenSpace()
        case false? where reservedSpace != nil: leftFullScreenSpace()
        default: break      // no answer from Finder is not a no
        }
    }

    /// The user pushed the window into a fullscreen space while docked: reserve a
    /// strip in the new space instead of the AX shrink. The space does not exist
    /// yet when the resize notification lands, so poll for it.
    private func adoptFullScreenSpace(attemptsLeft: Int = 8) {
        guard reservedSpace == nil else { return }
        guard let space = SpaceReservation.fullScreenSpace(of: windowID) else {
            guard !adoptingFullScreen || attemptsLeft < 8 else { return }    // one poll is enough
            guard attemptsLeft > 0, tracker.isFullScreen else {
                adoptingFullScreen = false
                if attemptsLeft <= 0 { devLog("fullscreen space never appeared for \(windowID)") }
                return
            }
            adoptingFullScreen = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                self?.adoptFullScreenSpace(attemptsLeft: attemptsLeft - 1)
            }
            return
        }
        adoptingFullScreen = false
        guard let f = tracker.currentFrame() else { return }
        devLog("window went fullscreen -> reserving strip in space \(space)")
        let before = TakenRoom(side: side, shrink: shrunkBy, height: terminalHeight)
        panel.setOverlay(true)
        // A whole screen of room: never carry over a height the old small window
        // forced on us.
        guard reserveStrip(max(terminalHeight, TerminalPanel.defaultHeight), in: space, from: f) else {
            panel.setOverlay(false)
            return
        }
        // macOS restores the pre-fullscreen frame later, and that frame still
        // carries our shrink: remember it so leaving fullscreen doesn't shrink
        // the window a second time.
        preFullScreen = before
        settlePanelAcrossTransition()   // the panel has to join the fullscreen space
        startFollowing()                // display links pause while off-space
    }

    /// The window left its fullscreen space: the reservation died with it, so
    /// free room the normal way: unless the restored frame already carries the
    /// shrink from before it went fullscreen.
    private func leftFullScreenSpace() {
        devLog("leftFullScreenSpace: splitterDragging=\(splitterDragging) height=\(terminalHeight)")
        guard tracker.currentFrame() != nil else { return }     // we are asked again
        reservedSpace = nil
        shrunkBy = 0
        panel.setOverlay(false)
        let before = preFullScreen
        preFullScreen = nil
        if let before, before.side == side {
            shrunkBy = before.shrink
            terminalHeight = before.height
            devLog("window left fullscreen -> resuming previous dock (\(shrunkBy))")
        } else {
            // The terminal was opened in there, or moved to another side.
            if let before { giveBack(before.shrink, on: before.side) }
            var fits = tracker.currentFrame().map(makeRoom) ?? false
            if !fits, let before {
                side = before.side      // back to the old side, as `changeSide` does
                panel.side = side
                fits = tracker.currentFrame().map(makeRoom) ?? false
            }
            guard fits else {
                devLog("window left fullscreen -> could not free room")
                moveToNewWindow()
                return
            }
            devLog("window left fullscreen -> docked (freed \(shrunkBy))")
        }
        lastBodyRect = .zero
        redock()
        settlePanelAcrossTransition()   // back in a normal space: the panel must return
        startFollowing()
    }

    // MARK: Geometry

    /// Shrink the Finder window along `side` and take what it gives for the terminal.
    /// False, with the window as it was, when it won't give up enough.
    private func makeRoom(from f0: CGRect) -> Bool {
        let extent = { [side] (f: CGRect) in side.isVertical ? f.width : f.height }
        var f = f0
        var grown: CGFloat = 0

        // A small window is still the user's window: grow it toward the dock
        // side to make room rather than giving up. The remainder after shrinking
        // must stay above Finder's own minimum window size (~300).
        let needed = TerminalPanel.minTerminalHeight + TerminalPanel.gap + 320
        if extent(f) < needed {
            tracker.adjust(side: side, by: needed - extent(f))
            let f2 = tracker.settledFrame(after: f) ?? f
            grown = extent(f2) - extent(f)
            if extent(f2) < needed - 2 {
                // Screen edge blocked the growth: undo; caller opens a new window.
                tracker.adjust(side: side, by: -grown)
                return false
            }
            f = f2
        }

        let wanted = min(TerminalPanel.defaultHeight + TerminalPanel.gap,
                         (extent(f) * 0.45).rounded())
        tracker.adjust(side: side, by: -wanted)
        // Verify what actually happened: AX resizes can silently clamp or fail.
        let freed = (tracker.settledFrame(after: f).map { Self.freedSpace(side: side, pre: f, post: $0) }) ?? 0
        guard freed >= TerminalPanel.minTerminalHeight + TerminalPanel.gap else {
            tracker.adjust(side: side, by: freed - grown)
            return false
        }
        shrunkBy = freed - grown
        terminalHeight = (freed - TerminalPanel.gap).rounded()
        return true
    }

    private static func freedSpace(side: DockSide, pre f: CGRect, post f2: CGRect) -> CGFloat {
        switch side {
        case .bottom: f2.minY - f.minY
        case .top: f.maxY - f2.maxY
        case .left: f2.minX - f.minX
        case .right: f.maxX - f2.maxX
        }
    }

    private func bodyRect(finder f: CGRect) -> CGRect {
        let g = TerminalPanel.gap
        let t = terminalHeight
        return switch side {
        case .bottom: CGRect(x: f.minX, y: f.minY - g - t, width: f.width, height: t)
        case .top: CGRect(x: f.minX, y: f.maxY + g, width: f.width, height: t)
        case .left: CGRect(x: f.minX - g - t, y: f.minY, width: t, height: f.height)
        case .right: CGRect(x: f.maxX + g, y: f.minY, width: t, height: f.height)
        }
    }

    func redock() {
        guard docked, let f = tracker.currentFrame() else { return }
        lastFinderFrame = f
        let rect = bodyRect(finder: f)
        guard rect != lastBodyRect else { return }
        lastBodyRect = rect
        panel.reDock(at: rect)
    }

    /// The terminal was clicked or our app came forward. macOS raises only the
    /// window that was hit, so the Finder window has to be raised too: they are
    /// one unit visually but two separate windows to the window server (there is
    /// no cross-app grouping: SLSSetWindowParent accepts the call and no-ops).
    func raiseWithWindow() {
        guard docked, panel.isShown, !tracker.isMinimized else { return }
        // An AX raise lifts the window as high as it goes without activating
        // Finder: just under the active app's windows. We are the active app
        // here, so that lands it directly beneath the panel: no z-order pinning
        // needed, and pinning would in fact drag the panel back down to whatever
        // level Finder happened to sit at.
        tracker.raise()
        panel.orderFrontRegardless()
    }

    /// Slot the panel directly above its Finder window in the global z-order.
    ///
    /// Uses the window id we already have. This runs three times per app switch and
    /// on every mouse-up, and the order call itself takes 20 microseconds. The id
    /// stays valid across fullscreen transitions (`attach(windowID:)` re-finds the
    /// same window by it).
    func reassertOrder() {
        guard panel.isVisible else { return }
        panel.order(.above, relativeTo: Int(windowID))
    }

    /// mouseDown snapshot (fed from the global mouseDown monitor). Prediction
    /// activates on the first geometry notification: which only arrives when
    /// the window really moves, so inner drags (text selection, file
    /// marquee) never drive the panel.
    ///
    /// Every click in every app comes here, so one outside the frame we already hold is turned
    /// away without asking Finder.
    func armDrag() {
        pendingDragAnchor = nil
        let mouse = NSEvent.mouseLocation
        guard docked, lastFinderFrame?.contains(mouse) ?? true,
              let f = tracker.currentFrame(), f.contains(mouse) else { return }
        pendingDragAnchor = (f, mouse)
        wake()
    }

    /// The active space changed.
    func spaceChanged() {
        guard docked else { return }    // the window is gone and we are asking about it
        followFullScreen()
        updatePanelVisibility()
        if !panel.isVisible { settlePanelAcrossTransition() }
    }

    /// The terminal is only on screen when its Finder window is: not minimised, not hidden with
    /// Finder, and on the space we are looking at.
    func updatePanelVisibility() {
        guard docked else { return }    // the window is gone and we are asking about it
        guard !tracker.isMinimized, !WindowTracker.isFinderHidden,
              WindowTracker.isOnScreen(windowID: windowID) else {
            if panel.isVisible { panel.orderOut(nil) }
            return
        }
        if !panel.isVisible || panel.alphaValue < 0.99 { panel.fadeIn() }
        lastBodyRect = .zero            // re-place from scratch after a switch
        wake()
        redock()
        reassertOrder()
    }

    /// A space transition takes ~1s, and the window is missing from the on-screen
    /// list while it runs: one look mid-flight would leave the panel hidden, so
    /// settle it over the whole transition.
    private func settlePanelAcrossTransition() {
        for delay in [0.3, 0.9, 1.6] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.updatePanelVisibility()
            }
        }
    }

    /// Mouse-riding drag prediction (fed from the global drag monitor).
    func predictDragPosition() {
        guard docked else { return }
        // Don't wait for the AX geometry notification (about 100 ms behind the
        // first movement) to start riding the mouse. The window server knows the
        // window's real position at once; asking it about one window id costs
        // well under a millisecond. AX is no use here: it reports the old frame
        // until Finder's own notification fires. An inner drag (text selection,
        // marquee) leaves the window where it is, so it still never drives the
        // panel.
        if dragBase == nil, !splitterDragging, let anchor = pendingDragAnchor,
           let f = WindowTracker.serverFrame(windowID: windowID), f.origin != anchor.finder.origin,
           f.size == anchor.finder.size {
            dragBase = anchor
        }
        guard let base = dragBase else { return }
        let mouse = NSEvent.mouseLocation
        let predicted = base.finder.offsetBy(dx: mouse.x - base.mouse.x,
                                             dy: mouse.y - base.mouse.y)
        let rect = bodyRect(finder: predicted)
        guard rect != lastBodyRect else { return }
        lastBodyRect = rect
        panel.reDock(at: rect)
    }

    func settleDrag() {
        // Only a click on our window can have moved it. The order is another matter: a menu
        // raises a window too, and putting the panel back over it asks Finder nothing.
        if pendingDragAnchor != nil || dragBase != nil { redock() }
        dragBase = nil
        pendingDragAnchor = nil
        reassertOrder()
        // Finder reports nothing when Merge All Windows puts our window behind another one as a
        // tab. The tab bar is there 0.1 s after the click (measured).
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, !WindowTracker.isOnScreen(windowID: windowID) else { return }
            updatePanelVisibility()
        }
    }

    private func startFollowing() {
        // A display link pauses when its view's window leaves the active space
        // and does not always resume: rebuild it after a space round trip.
        displayLink?.invalidate()
        displayLink = nil
        guard let view = panel.contentView else { return }
        let link = view.displayLink(target: self, selector: #selector(followTick))
        link.add(to: .main, forMode: .common)
        link.isPaused = true
        displayLink = link
    }

    @objc private func followTick() {
        guard panel.isShown else { displayLink?.isPaused = true; return }
        // The end of a resize is read here and not from a mouse-up: one can go missing in a
        // space switch, and the drag flag left set would kill the follow prediction.
        if splitterDragging, NSEvent.pressedMouseButtons & 1 == 0 { endResizeDrag() }
        if applyResizeDrag() { return }
        guard dragBase == nil else { return }
        // Each poll costs two AX round trips into Finder. Idle windows are the
        // normal case, so stop the link entirely and let `wake()` restart it:
        // a geometry notification or a mouse-down always precedes real motion.
        let buttonDown = NSEvent.pressedMouseButtons & 1 != 0
        let recentMotion = Date().timeIntervalSince(lastGeometryEvent) < 0.5
        guard buttonDown || recentMotion else {
            displayLink?.isPaused = true
            return
        }
        redock()
    }

    /// Resume the follow poll: something is about to move.
    private func wake() {
        displayLink?.isPaused = false
    }

    // MARK: Closing

    /// Toggle-off entry point: ask first if something is running (the hotkey
    /// must not silently kill a busy process), then close.
    func requestClose() {
        guard isBusy else { finish(); return }
        presentTerminateAlert { [weak self] response in
            if response == .alertFirstButtonReturn { self?.finish() }
        }
    }

    /// Every way this terminal ends comes through here. The window gets its size back before it
    /// closes: Finder opens the folder again in the size its window had then.
    private func finish(closingWindow: Bool = false, endingShell: Bool = true) {
        teardown()
        // Fade first: Finder's close animation then runs alongside it rather than the panel
        // vanishing once the window is already gone.
        panel.hide()
        restoreWindow()
        if closingWindow { tracker.pressCloseButton() }
        if endingShell { session.terminate() }
        onFinished?(self)
    }

    /// Hand the window back exactly as we found it: its own size, and its
    /// fullscreen space when it had one.
    func restoreWindow() {
        let space = reservedSpace
        let taken = space == nil ? TakenRoom(side: side, shrink: shrunkBy, height: terminalHeight) : preFullScreen
        shrunkBy = 0
        docked = false
        reservedSpace = nil
        if let space { SpaceReservation.clear(space: space) }   // the space gets its full layout back
        guard let taken, taken.shrink != 0 else { return }
        if tracker.fullScreenState ?? (space != nil) {
            onOwesRoom?(windowID, taken)    // a fullscreen window takes no size from us
        } else {
            tracker.adjust(side: taken.side, by: taken.shrink)
        }
    }

    /// Give the window back what was taken from it on `side`, and wait until it has it.
    private func giveBack(_ room: CGFloat, on side: DockSide) {
        guard room != 0 else { return }
        // Read before the write: Finder has applied it by the time the write returns, and
        // a wait for a change that has already come runs its whole 0.15 s.
        let before = tracker.currentFrame()
        tracker.adjust(side: side, by: room)
        if let before { _ = tracker.settledFrame(after: before) }
    }

    func applyTheme() {
        panel.applyTheme(session.applyTheme())
    }

    /// True when something beyond the idle shell is running here.
    var isBusy: Bool { !session.runningProcessNames().isEmpty }

    /// Move the terminal to another edge of the same window, live: hand the old
    /// edge back, take the new one. Works in a fullscreen space too (the strip is
    /// re-reserved on the new edge). Reverts if the new edge cannot make room.
    func changeSide(to newSide: DockSide) {
        guard newSide != side, docked else { return }
        let previous = side
        let height = terminalHeight
        let space = reservedSpace

        // Give the old edge back before claiming the new one, or the window ends
        // up short on both.
        if let space {
            SpaceReservation.clear(space: space)
            reservedSpace = nil
        } else {
            giveBack(shrunkBy, on: previous)
        }
        shrunkBy = 0
        side = newSide
        panel.side = newSide

        var ok = false
        if let space, let f = tracker.currentFrame() {
            ok = reserveStrip(height, in: space, from: f)
        } else if let f = tracker.currentFrame() {
            ok = makeRoom(from: f)
        }
        guard ok else {
            devLog("changeSide: \(newSide.rawValue) made no room -> reverting")
            side = previous
            panel.side = previous
            if let space, let f = tracker.currentFrame() {
                _ = reserveStrip(height, in: space, from: f)
            } else if let f = tracker.currentFrame() {
                _ = makeRoom(from: f)
            }
            lastBodyRect = .zero
            redock()
            return
        }
        lastBodyRect = .zero
        redock()
        reassertOrder()
        wake()
    }

#if DEBUG
    /// Dev: drive the splitter without a mouse.
    func devSplitterDrag(_ delta: CGFloat) {
        panel.onResizeDrag?(delta)
        _ = applyResizeDrag()       // the display tick would do this
    }

    /// Dev: drive the outer edge without a mouse.
    func devOuterDrag(_ delta: CGFloat) {
        panel.onBottomResizeDrag?(delta)
        _ = applyResizeDrag()
    }
#endif

    /// Last Finder window frame we read (Cocoa space). Lets the event tap rule a
    /// click out without asking Finder anything.
    private var lastFinderFrame: CGRect?

    /// Could `point` (AX/CGEvent space) be on a title-bar button of this window?
    ///
    /// The tap sees every click in every app and used to answer each with several
    /// AX round trips into Finder, about 0.2 ms normally and a stall of a second
    /// or more when Finder hangs, with every click on the machine waiting behind
    /// it. A click nowhere near the top-left corner of the window is rejected
    /// here from the frame we already hold. Unknown frame: fall through to AX.
    private func mayBeTitleBarButton(_ point: CGPoint) -> Bool {
        guard let f = lastFinderFrame else { return true }
        let p = WindowTracker.axToCocoa(CGRect(origin: point, size: .zero)).origin
        return CGRect(x: f.minX - 6, y: f.maxY - 70, width: 190, height: 76).contains(p)
    }

    /// True when `point` (AX/CGEvent space) is on this window's close button.
    func ownsCloseButton(at point: CGPoint) -> Bool {
        guard mayBeTitleBarButton(point), let rect = tracker.closeButtonFrame() else { return false }
        return rect.contains(point)
    }

    /// A minimise just started (yellow button clicked at `point`, or Cmd-M with
    /// this window focused): fade out alongside the Dock animation instead of
    /// waiting for the AX notification, which only lands once it has finished.
    func minimizeStarting(at point: CGPoint?) -> Bool {
        guard panel.isShown else { return false }
        if let point, !mayBeTitleBarButton(point) { return false }
        guard !tracker.isMinimized else { return false }
        if let point {
            guard tracker.minimizeButtonFrame()?.contains(point) == true else { return false }
        }
        panel.fadeOut()
        // The window server decides on mouse-up: a press that drags away, or a
        // Cmd-M the window ignored, never minimises. Put the panel back then.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            guard let self, !self.tracker.isMinimized, self.docked else { return }
            self.updatePanelVisibility()
        }
        return true
    }

    private func teardown() {
        displayLink?.invalidate()
        displayLink = nil
        tracker.stopObserving()
    }

    /// The Finder window disappeared (red button, or Cmd-W we let through): or
    /// a fullscreen transition just swapped its AX element while the window
    /// itself lives on.
    private func windowWasClosed(checksLeft: Int = 3, left: Set<CGWindowID> = WindowTracker.all) {
        if followTab(left: left) { return }
        if WindowTracker.exists(windowID: windowID), tracker.attach(windowID: windowID) != nil {
            devLog("stale destroy notification -> re-attached to \(windowID)")
            tracker.startObserving()
            followFullScreen()
            redock()
            reassertOrder()
            return
        }
        // What comes now ends the shell, so ask more than once: in 1 of 41 closed tabs, the tab
        // that takes over was not found at the first try.
        if checksLeft > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                guard let self, docked else { return }
                windowWasClosed(checksLeft: checksLeft - 1, left: left)
            }
            return
        }
        forgetWindow()
        teardown()

        // Warn per the ALERTS setting; Cancel re-docks the session to a new window.
        guard AppSettings.alertAlways || isBusy else { finish(); return }
        presentTerminateAlert { [weak self] response in
            guard let self else { return }
            switch response {
            case .alertFirstButtonReturn:
                finish()
            case .alertSecondButtonReturn:
                moveToNewWindow()
            default:
                break   // superseded (.stop): a newer alert owns the decision
            }
        }
    }

    /// Finder quit, or crashed, and took its windows along. Accessibility reports nothing then.
    func finderQuit() {
        forgetWindow()
        if isBusy { moveToNewWindow() } else { finish() }
    }

    /// The window took its size and its fullscreen space with it: nothing to give back.
    private func forgetWindow() {
        shrunkBy = 0
        reservedSpace = nil
        docked = false
    }

    /// The shell lives on in a new window, on the folder it was showing.
    private func moveToNewWindow() {
        let folder = session.currentDir
        finish(endingShell: false)
        onWantsNewWindow?(session, folder)
    }

    /// A close was intercepted BEFORE Finder acted on it (Cmd-W or the red
    /// button): ask first: always, or only while a process runs, per the ALERTS
    /// setting. Cancel leaves the window exactly as it was.
    func confirmClose() {
        guard !hasTabs else { tracker.pressCloseButton(); return }
        guard AppSettings.alertAlways || isBusy else { finish(closingWindow: true); return }
        presentTerminateAlert { [weak self] response in
            // Cancel: the window stays open.
            if response == .alertFirstButtonReturn { self?.finish(closingWindow: true) }
        }
    }

    private func presentTerminateAlert(completion: @escaping (NSApplication.ModalResponse) -> Void) {
        // A newer question supersedes an older one (e.g. red close button while
        // the toggle-off alert is up): abort it: .stop matches no button, so
        // its completion is a no-op: instead of queueing a second sheet.
        if let sheet = panel.attachedSheet { panel.endSheet(sheet, returnCode: .stop) }
        let alert = NSAlert()
        alert.messageText = "Close this terminal?"
        let running = session.runningProcessNames()
        if !running.isEmpty { alert.informativeText = TerminalSession.warning(about: running) }
        alert.addButton(withTitle: "Close")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        alert.beginSheetModal(for: panel, completionHandler: completion)
    }
}
