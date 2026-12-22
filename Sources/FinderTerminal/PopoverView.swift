import Combine
import Observation
import SwiftUI
import ServiceManagement

// MARK: - Brandbook 2.6: AppColors

enum AppColors {
    static let brand = Color(red: 0xa0/255.0, green: 0x18/255.0, blue: 0x18/255.0)
}

// MARK: - Brandbook 2.7: View extensions

extension View {
    func expandTapTarget() -> some View {
        contentShape(Rectangle())
    }
}

// MARK: - Brandbook 7.1: PressedButtonStyle

/// Full opacity at rest, 0.7 only while pressed. No hover state anywhere: no
/// tint, no dimming, no animation.
struct PressedButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .foregroundStyle(.primary)
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1.0) : 0.4)
    }
}

// MARK: - Brandbook 7.2: Launch at Login toggle

/// The login item behind both Open at Login switches, the panel's footer and the
/// Settings window's General section: one observed value, so a click in either
/// place shows in the other at once (brandbook 7.2).
@MainActor
@Observable
final class LaunchAtLogin {
    static let shared = LaunchAtLogin()

    private(set) var isEnabled = SMAppService.mainApp.status == .enabled
    @ObservationIgnored private var observer: NSObjectProtocol?
    /// Each read takes a ticket, and only the newest may write: a read started before a
    /// click could otherwise land after it and turn the switch back.
    @ObservationIgnored private var generation = 0

    /// One observer for the whole app: each switch used to refresh on every activation.
    private init() {
        observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    /// Asks the login items service off the main thread; the answer lands on main.
    func refresh() {
        generation += 1
        let ticket = generation
        Task {
            let enabled = await Self.readStatus()
            guard ticket == generation, isEnabled != enabled else { return }
            isEnabled = enabled
        }
    }

    @concurrent
    nonisolated private static func readStatus() async -> Bool {
        return SMAppService.mainApp.status == .enabled
    }

    /// The click, and the only path that writes: never onChange, whose firing on a
    /// read would unregister a login item the user had only switched off in System
    /// Settings, which is how Imperator HotCorners found it.
    func set(_ enabled: Bool) {
        isEnabled = enabled   // the switch follows the click at once
        let service = SMAppService.mainApp
        do {
            if enabled { try service.register() } else { try service.unregister() }
        } catch {}
        // A login item switched off in System Settings needs the user's approval there.
        if enabled, service.status == .requiresApproval { SMAppService.openSystemSettingsLoginItems() }
        refresh()   // what macOS did, not what was asked
    }
}

struct LaunchAtLoginToggle: View {
    private let login = LaunchAtLogin.shared

    var body: some View {
        let isOn = login.isEnabled
        // Brandbook 7.2: 8pt from the label to the drawn switch, scaled from the
        // label's side.
        HStack(spacing: 8) {
            Text("Open at Login")
                .font(.caption)
            // A binding with an action, never onChange: the click is the only write.
            Toggle("Open at Login", isOn: Binding(get: { isOn }, set: { login.set($0) }))
                .toggleStyle(.switch)
                .scaleEffect(0.55, anchor: .leading)
                .tint(AppColors.brand)
                .labelsHidden()
        }
        // The switch keeps a 24pt layout height; the row is held to 16pt (7.2).
        .frame(height: 16)
        // Login Items can change in System Settings: read macOS again whenever it shows.
        .onAppear { login.refresh() }
    }
}

// MARK: - Brandbook 18.3: Popover content

struct PopoverContentView: View {
    let onShowAbout: () -> Void
    let onShowSettings: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            // HEADER -- the app's own glyph and the name, nothing else (9.1)
            HStack(spacing: 8) {
                Image(nsImage: StatusItemIcon.make(size: 16))
                    .renderingMode(.template)
                    .foregroundStyle(.white)
                    .frame(width: 16, height: 16)
                    // Brandbook 9.1: the frame glyph is drawn 1pt inside its 16pt
                    // image on each side (measured on a capture); pulled out so it
                    // sits 16pt from the panel edge and 8pt from the name as drawn.
                    .padding(.horizontal, -1)
                Text("Imperator FinderTerminal")
                    .font(.headline)
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            Divider()

            // CONTENT
            VStack(alignment: .leading, spacing: 16) {
                ShortcutSettings()

                VStack(alignment: .leading, spacing: 8) {
                    sectionHeader("POSITION")
                    PositionRadios()
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // Brandbook 4.1: every band 16pt at the sides, 12pt above and below.
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            // Only present when GitHub has a newer release than this build.
            // Sits above the footer so it reads as news about the app rather
            // than as one more thing to operate.
            if let update = UpdateChecker.shared.available {
                Divider()

                HStack(spacing: 8) {
                    Image(systemName: "arrow.down.circle.fill")
                        .resizable()
                        .frame(width: 16, height: 16)
                        .foregroundStyle(Color.primary)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Version \(update.version) is out")
                            .font(.system(size: 13))
                        Text("You have \(UpdateChecker.currentVersion)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(action: { UpdateChecker.open(update.page) }) {
                        Text("Download").font(.caption)
                    }
                    .buttonStyle(PressedButtonStyle())
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            }

            Divider()

            // FOOTER -- LaunchAtLogin LEFT, actions RIGHT (9.2; About next to Quit, 10.1)
            HStack {
                LaunchAtLoginToggle()
                Spacer()
                Button(action: onShowSettings) {
                    HStack(spacing: 4) {
                        Image(systemName: "gear")
                        Text("Settings")
                    }
                    .font(.caption)
                }
                .buttonStyle(PressedButtonStyle())
                Button(action: onShowAbout) {
                    Text("About").font(.caption)
                }
                .buttonStyle(PressedButtonStyle())
                Button(action: { NSApp.terminate(nil) }) {
                    Text("Quit").font(.caption)
                }
                .buttonStyle(PressedButtonStyle())
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        // Brandbook 5.1: standard popover width 340pt, height content-driven.
        .frame(width: 340)
        .fixedSize(horizontal: false, vertical: true)
        .background(Color.black.opacity(0.15))
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.secondary)
    }
}

// MARK: - Shared settings controls (popover + Settings window)

/// The shortcut row: the label, and the keys on a red button (brandbook 7.1's
/// primary button, compact). A click records a new shortcut; Esc cancels.
struct ShortcutSettings: View {
    @AppStorage(AppSettings.hotkeyKeyCodeKey) private var hotkeyCode = AppSettings.defaultHotkeyKeyCode
    @AppStorage(AppSettings.hotkeyModifiersKey) private var hotkeyMods = AppSettings.defaultHotkeyModifiers
    @State private var isRecording = false
    /// A key was pressed that cannot be a shortcut by itself.
    @State private var needsModifier = false
    @State private var recordMonitor: Any?
    private let hotkey = Hotkey.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text("Keyboard Shortcut")
                    .font(.system(size: 13))
                Spacer(minLength: 8)
                shortcutButton
            }
            if hotkey.isTaken {
                Text("Another app uses this shortcut.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
        // The other app may have quit since we were told.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            if hotkey.isTaken { hotkey.register() }
        }
        // The recording ends with the window it was started in. `onDisappear` is not enough:
        // it does not come when a panel or a window closes, because the view stays inside it.
        // The monitor then went on swallowing every key in the app, the terminals' included,
        // until a key with a modifier became the new shortcut.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { _ in stopRecording() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in stopRecording() }
        .onDisappear { stopRecording() }
    }

    /// Red with the keys on it; grey while it listens for new ones, so the state
    /// reads without a second line.
    private var shortcutButton: some View {
        let text = isRecording
            ? (needsModifier ? "Add ⌘, ⌥ or ⌃" : "Press keys")
            : Hotkey.display(keyCode: UInt32(hotkeyCode), modifiers: UInt32(hotkeyMods))
        return Button(action: { isRecording ? stopRecording() : startRecording() }) {
            Text(text)
                .font(.system(size: 12, weight: .semibold))
                .tracking(text.count <= 4 ? 3 : 0)
                .foregroundStyle(Color.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background { RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(isRecording ? Color.white.opacity(0.10) : AppColors.brand) }
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(PressedButtonStyle())
        .help(isRecording ? "Press the new shortcut. Esc cancels." : "Click, then press a new shortcut")
    }

    private func startRecording() {
        isRecording = true
        needsModifier = false
        let window = NSApp.keyWindow ?? NSApp.currentEvent?.window
        recordMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak window] event in
            // Typed in another of the app's windows: not a shortcut, so it goes where it was meant.
            if let window, event.window !== window {
                stopRecording()
                return event
            }
            if event.keyCode == 53 {              // Escape cancels
                stopRecording()
                return nil
            }
            let mods = Hotkey.carbonModifiers(from: event.modifierFlags)
            guard Hotkey.allows(modifiers: mods) else { needsModifier = true; return nil }
            hotkeyCode = Int(event.keyCode)
            hotkeyMods = Int(mods)
            stopRecording()
            return nil
        }
    }

    private func stopRecording() {
        isRecording = false
        if let m = recordMonitor { NSEvent.removeMonitor(m) }
        recordMonitor = nil
    }
}

/// Warn on window close: always, or only with a live process.
struct AlertsRadios: View {
    @AppStorage(AppSettings.alertModeKey) private var alertMode = AppSettings.defaultAlertMode

    var body: some View {
        SegmentRow {
            SegmentButton(label: "Always", selected: alertMode == "always") { alertMode = "always" }
            SegmentButton(label: "Running processes", selected: alertMode == "busy") { alertMode = "busy" }
        }
    }
}

/// Who has the keyboard when the terminal opens.
struct FocusRadios: View {
    @AppStorage(AppSettings.focusKey) private var focus = AppSettings.defaultFocus

    var body: some View {
        SegmentRow {
            SegmentButton(label: "Finder", selected: focus == "finder") { focus = "finder" }
            SegmentButton(label: "FinderTerminal", selected: focus != "finder") { focus = "terminal" }
        }
    }
}

/// One row, four equal-width dock-side choices.
struct PositionRadios: View {
    @AppStorage(AppSettings.positionKey) private var position = AppSettings.defaultPosition.rawValue

    var body: some View {
        SegmentRow {
            ForEach(DockSide.allCases) { s in
                SegmentButton(label: s.label, selected: position == s.rawValue) { position = s.rawValue }
            }
        }
    }
}

/// Equal-width choice buttons in one row. Exactly one is filled with the brand
/// colour, so the current choice reads from across the room instead of from a
/// 11 pt dot.
struct SegmentRow<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(spacing: 6) { content() }
    }
}

struct SegmentButton: View {
    let label: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
        }
        .buttonStyle(SegmentStyle(selected: selected))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Brandbook 7.20: 6pt corner, no hover, 0.20 while pressed.
private struct SegmentStyle: ButtonStyle {
    let selected: Bool

    func makeBody(configuration: Configuration) -> some View {
        let fill: Color = selected
            ? AppColors.brand
            : Color.white.opacity(configuration.isPressed ? 0.20 : 0.10)
        configuration.label
            .foregroundStyle(selected ? Color.white : Color.primary)
            .background { RoundedRectangle(cornerRadius: 6, style: .continuous).fill(fill) }
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

// MARK: - Brandbook 10.3: About view

struct AboutView: View {
    /// The bundle's own icon, loaded by name rather than through
    /// `NSApp.applicationIconImage`, which returns an empty image in an
    /// LSUIElement app: SwiftUI then lays the panel out short with no icon.
    private static var iconImage: NSImage {
        if let named = NSImage(named: "AppIcon") { return named }
        if let url = Bundle.main.url(forResource: "AppIcon", withExtension: "icns"),
           let fromFile = NSImage(contentsOf: url) {
            return fromFile
        }
        return NSApp.applicationIconImage
    }

    private var version: String {
        let v = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let b = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "Version \(v) (Build \(b))"
    }

    private var copyright: String {
        let year = Calendar.current.component(.year, from: Date())
        return "© 1986-\(year) Goran Imperator"
    }

    var body: some View {
        VStack(alignment: .center, spacing: 12) {
            Image(nsImage: Self.iconImage)
                .resizable()
                .interpolation(.high)
                .frame(width: 64, height: 64)
            Text("Imperator FinderTerminal")
                .font(.headline)
            Text(version)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(copyright)
                .font(.caption)
                .foregroundStyle(.secondary)
            // Brandbook 10.3: grey like the version line, never red, never
            // underlined, no hover. A Button, not a Link: a Link turns the
            // pointer into a pointing hand, and 7.16 keeps the system arrow.
            Button {
                NSWorkspace.shared.open(URL(string: "https://www.goranimperator.com")!)
            } label: {
                Text("www.goranimperator.com")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(PressedButtonStyle())
            .help("Open www.goranimperator.com")
        }
        .padding(24)
        .frame(width: 300, height: 260)
    }
}
