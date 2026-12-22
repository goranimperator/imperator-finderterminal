import AppKit
import SwiftTerm

/// Keeps programs in the terminal from reading the user's clipboard.
///
/// A program can ask its terminal for the clipboard with an escape sequence (OSC 52), and
/// SwiftTerm's `LocalProcessTerminalView` answers with whatever is on it. A password copied a
/// minute ago went to any program that printed the request, the far end of an ssh session
/// included. That method is `public`, not `open`, so a subclass cannot replace it. This
/// delegate stands in front of the view instead: every call goes on to the view, and only the
/// clipboard question gets no answer. Writing to the clipboard still works, which is what tmux
/// and vim use the sequence for.
///
/// `terminalDelegate` is weak, so the session keeps this object alive. With it gone, or `send`
/// missing, a program gets no answer to its other questions either, and no mouse. (Keys do not
/// come through here: the view gives them to the shell itself.) When the SwiftTerm pin moves,
/// compare the methods below with `TerminalViewDelegate`. A method the protocol gives a default
/// does not fail the build when it is missing here.
final class ClipboardGuard: TerminalViewDelegate {
    private weak var view: LocalProcessTerminalView?

    init(for view: LocalProcessTerminalView) {
        self.view = view
        view.terminalDelegate = self
    }

    /// The one call that is not passed on.
    func clipboardRead(source: TerminalView) -> Data? { nil }

    // MARK: Passed on to the view

    func send(source: TerminalView, data: ArraySlice<UInt8>) {
        view?.send(source: source, data: data)
    }

    func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        view?.sizeChanged(source: source, newCols: newCols, newRows: newRows)
    }

    func setTerminalTitle(source: TerminalView, title: String) {
        view?.setTerminalTitle(source: source, title: title)
    }

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        view?.hostCurrentDirectoryUpdate(source: source, directory: directory)
    }

    func scrolled(source: TerminalView, position: Double) {
        view?.scrolled(source: source, position: position)
    }

    /// The older `requestOpenLink(source:link:params:)` is not here: the view asks itself for
    /// it, as the delegate it names in this call.
    func requestOpenLink(source: TerminalView, request: TerminalLinkRequest) {
        view?.requestOpenLink(source: source, request: request)
    }

    func bell(source: TerminalView) {
        view?.bell(source: source)
    }

    func bell(source: TerminalView, style: BellStyle) {
        view?.bell(source: source, style: style)
    }

    func clipboardCopy(source: TerminalView, content: Data) {
        view?.clipboardCopy(source: source, content: content)
    }

    func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {
        view?.iTermContent(source: source, content: content)
    }

    func rangeChanged(source: TerminalView, startY: Int, endY: Int) {
        view?.rangeChanged(source: source, startY: startY, endY: endY)
    }

    func programStatusChanged(source: TerminalView, records: [TerminalProgramStatus]) {
        view?.programStatusChanged(source: source, records: records)
    }

    func selectionFinished(source: TerminalView) {
        view?.selectionFinished(source: source)
    }

    func progressReport(source: TerminalView, report: Terminal.ProgressReport) {
        view?.progressReport(source: source, report: report)
    }

    func notification(source: TerminalView, title: String, body: String) {
        view?.notification(source: source, title: title, body: body)
    }

    // The newer clipboard protocol asks before it reads, and the view refuses it as long as
    // the app has not turned it on. The answers are the view's own.

    func kittyClipboardCapabilities(source: TerminalView) -> KittyClipboardCapabilities {
        view?.kittyClipboardCapabilities(source: source) ?? []
    }

    func kittyClipboardAvailableMimeTypes(source: TerminalView, location: KittyClipboardLocation) -> [String]? {
        view?.kittyClipboardAvailableMimeTypes(source: source, location: location)
    }

    func kittyClipboardRead(source: TerminalView, location: KittyClipboardLocation,
                            mimeType: String) -> KittyClipboardReadResult? {
        view?.kittyClipboardRead(source: source, location: location, mimeType: mimeType)
    }

    func kittyClipboardWrite(source: TerminalView, location: KittyClipboardLocation,
                             content: KittyClipboardWriteContent) -> KittyClipboardWriteResult {
        view?.kittyClipboardWrite(source: source, location: location, content: content) ?? .unsupported
    }

    func kittyClipboardRequestPermission(source: TerminalView,
                                         request: KittyClipboardPermissionRequest) -> KittyClipboardPermissionResult {
        view?.kittyClipboardRequestPermission(source: source, request: request) ?? .deny
    }
}
