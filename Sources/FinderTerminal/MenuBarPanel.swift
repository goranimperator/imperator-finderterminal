import AppKit
import SwiftUI

final class MenuBarPanel: NSPanel {
    static let cornerRadius: CGFloat = 16.75   // macOS 27.3's own menu bar panels (6.1)

    private let host: NSHostingView<AnyView>
    private let container = NSVisualEffectView()
    private var clickMonitor: Any?
    private var localClickMonitor: Any?
    private var keyMonitor: Any?
    private var resignObserver: NSObjectProtocol?
    private weak var anchor: NSStatusBarButton?

    /// Called when the panel closes itself, so the owner can keep the status
    /// item's pressed state honest.
    var onClose: (() -> Void)?

    /// The height the panel opens at, when the app computes it itself. A list
    /// whose rows are laid out by hand knows its own height, and SwiftUI's
    /// fitting size can be a point short, which opens the panel clipped.
    var contentHeight: (() -> CGFloat)?

    /// Asked before an outside click closes the panel. An app that owns a
    /// second window (an NSColorPanel, say) has to be able to say so.
    var shouldCloseOnOutsideClick: () -> Bool = { true }

    init<Content: View>(content: Content, width: CGFloat) {
        host = NSHostingView(rootView: AnyView(content))
        super.init(contentRect: NSRect(x: 0, y: 0, width: width, height: 100),
                   styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)

        // isFloatingPanel sets the level itself, so it goes first: after
        // .popUpMenu it would drop the panel back under the Dock and the menu bar.
        isFloatingPanel = true
        level = .popUpMenu
        // Closed, not hidden, when the app goes to the back (resignObserver): a panel
        // AppKit hid kept its monitors, and every click in every other app woke this
        // one until the next click on the status item.
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        isMovable = false
        // No animation: macOS puts its own menu bar panels up and takes them down
        // instantly, and a fade is what marks an app as not part of the system.
        animationBehavior = .none

        container.material = .popover
        container.blendingMode = .behindWindow
        container.state = .active
        container.wantsLayer = true
        container.layer?.cornerRadius = Self.cornerRadius
        container.layer?.cornerCurve = .continuous
        container.layer?.masksToBounds = true

        host.translatesAutoresizingMaskIntoConstraints = false
        container.addSubview(host)
        NSLayoutConstraint.activate([
            host.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            host.topAnchor.constraint(equalTo: container.topAnchor),
            host.bottomAnchor.constraint(equalTo: container.bottomAnchor),
        ])
        contentView = container
    }

    var isShown: Bool { isVisible }

    func show(from button: NSStatusBarButton) {
        guard let buttonWindow = button.window else { return }
        anchor = button

        let height = contentHeight?() ?? host.fittingSize.height
        setContentSize(NSSize(width: frame.width, height: height))

        let buttonFrame = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let screen = buttonWindow.screen ?? NSScreen.main
        var x = buttonFrame.midX - frame.width / 2
        // Keep the panel on screen when the item sits near an edge, the way the
        // system's own panels slide rather than hang off.
        if let visible = screen?.visibleFrame {
            x = min(max(x, visible.minX + 8), visible.maxX - frame.width - 8)
        }
        // The top edge sits on the menu bar's bottom edge, where macOS 27's own panels
        // sit. The status item's window is the full height of the bar; the button in it
        // is shorter, and a panel placed under the button rose 2 pt into the bar.
        setFrameTopLeftPoint(NSPoint(x: x, y: buttonWindow.frame.minY))

        orderFrontRegardless()
        startMonitoring()
    }

    /// An override, so every close() in the app lands here and the monitors go
    /// with the panel. A close(_:) with a default argument would be a second
    /// method beside NSWindow's, and a plain close() call would skip it.
    override func close() {
        // A sheet left attached would be parked with the panel and come back on the
        // next open, still waiting for an answer. Closing cancels it.
        if let sheet = attachedSheet {
            endSheet(sheet, returnCode: .cancel)
        }
        stopMonitoring()
        super.close()
        onClose?()
    }

    /// Fits the panel to its content again, its top edge staying on the menu bar. For
    /// an app that sets `contentHeight` and changes what it returns, an accordion
    /// opening in a list it lays out itself, say: the hosting view resizes the panel
    /// for content that measures itself, but not for a height the app computes.
    func layoutChanged() {
        guard isVisible else { return }
        // Lays out a change made just before the call, so the height read is the new one.
        host.layoutSubtreeIfNeeded()
        let height = contentHeight?() ?? host.fittingSize.height
        guard abs(height - contentLayoutRect.height) > 0.5 else { return }
        let top = frame.maxY
        setContentSize(NSSize(width: frame.width, height: height))
        setFrameTopLeftPoint(NSPoint(x: frame.minX, y: top))
    }

    private func startMonitoring() {
        stopMonitoring()
        clickMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] _ in
            // Closed already, or busy with a sheet.
            guard let self, self.isVisible, self.attachedSheet == nil else { return }
            guard self.shouldCloseOnOutsideClick() else { return }
            let pointer = NSEvent.mouseLocation
            // The status item's own click is the toggle. Closing here too races
            // the button's action, which then reopens what it just closed.
            if let window = self.anchor?.window, window.frame.contains(pointer) { return }
            // A global monitor is meant to see only other applications, but the
            // first click into an inactive accessory app reaches it too, ahead
            // of the control under the cursor. Decide outside from where the
            // pointer is, not from which monitor saw the event.
            if self.frame.contains(pointer) { return }
            self.close()
        }
        // The global monitor sees only other applications. A click in another of
        // the app's own windows (its Settings window, say) closes the panel too, as
        // the system's own panels close on any click elsewhere. Menu tracking never
        // reaches a local monitor, so choosing from a pop-up in the panel is safe.
        localClickMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .rightMouseDown]
        ) { [weak self] event in
            guard let self, self.isVisible, self.attachedSheet == nil,
                  let window = event.window, window !== self,
                  window !== self.anchor?.window,
                  self.shouldCloseOnOutsideClick() else { return event }
            // A click in a menu bar lands on one of this app's own status items, which
            // can arrive in a window that is not the anchor's (the item on another
            // display, say). The item's toggle decides, as above (Imperator HotCorners).
            if Self.isMenuBarPoint(window.convertPoint(toScreen: event.locationInWindow)) { return event }
            self.close()
            return event
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            // Escape closes the panel; a sheet on it, or another of the app's
            // windows, gets its own Escape.
            guard event.keyCode == 53, let self, self.isVisible, self.attachedSheet == nil else { return event }
            if let window = event.window, window !== self { return event }
            self.close()
            return nil
        }
        // The app going to the back, by Cmd-Tab or a click the global monitor did not
        // see, closes the panel, as the system's own panels close.
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isVisible, self.attachedSheet == nil else { return }
                // A click on the status item resigns the app before the item's action
                // arrives: macOS 27 hosts status items in a scene of their own. The
                // item's toggle closes the panel then, and closing here as well let that
                // action find it closed and open it again. Only while the button is down:
                // a Cmd-Tab with the pointer resting on the item still closes the panel.
                if NSEvent.pressedMouseButtons & 1 != 0, let window = self.anchor?.window,
                   window.frame.contains(NSEvent.mouseLocation) { return }
                self.close()
            }
        }
    }

    private func stopMonitoring() {
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        if let localClickMonitor { NSEvent.removeMonitor(localClickMonitor) }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        clickMonitor = nil
        localClickMonitor = nil
        keyMonitor = nil
        resignObserver = nil
    }

    /// Whether a screen point is in a screen's menu bar.
    static func isMenuBarPoint(_ point: NSPoint) -> Bool {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) else { return false }
        return point.y > screen.frame.maxY - menuBarHeight(of: screen)
    }

    /// The menu bar's height on a screen. `NSStatusBar.thickness` is the short bar; on a
    /// display with a notch the bar is as tall as the notch, and a click on the lower part
    /// of an item would otherwise count as outside.
    static func menuBarHeight(of screen: NSScreen) -> CGFloat {
        max(NSStatusBar.system.thickness,
            screen.frame.maxY - screen.visibleFrame.maxY,
            screen.safeAreaInsets.top)
    }

    // A borderless panel refuses key status by default, which leaves the
    // SwiftUI content unable to take Escape or drive its controls.
    override var canBecomeKey: Bool { true }

    // Isolated: the monitors are main actor state (see below).
    isolated deinit { stopMonitoring() }
}
