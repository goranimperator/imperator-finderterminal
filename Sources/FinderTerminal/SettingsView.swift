import SwiftUI

/// Settings window content: titled sections, each one rounded card of rows (the
/// Dock Folders pattern). Collapsible rows follow brandbook 7.4: button-based
/// accordion headers with a rotating chevron.
struct SettingsView: View {
    /// Reports the content's natural height so the window can size itself to it
    /// exactly: no guessed constant to update every time a row is added, and no
    /// scrollbar until the accordions expand past the screen.
    var onContentHeight: (CGFloat) -> Void = { _ in }

    @AppStorage(AppSettings.themeKey) private var themeSelection = ThemeSelection.profile.storageValue
    @AppStorage(AppSettings.fontSizeKey) private var fontSize = 0.0
    @AppStorage(AppSettings.hideInMissionControlKey) private var hideInMissionControl = false
    @AppStorage(UpdateChecker.enabledKey) private var checkForUpdates = true
    @State private var customThemes = AppSettings.customThemes
    @State private var themesExpanded = false
    @State private var customExpanded = false
    @State private var expandedTheme: UUID?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                section("Keyboard") {
                    ShortcutSettings()
                        .padding(.vertical, 12)
                }

                section("Window") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Position").font(.system(size: 13))
                        PositionRadios()
                    }
                    .padding(.vertical, 10)
                    rowDivider
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Focus on open").font(.system(size: 13))
                        FocusRadios()
                    }
                    .padding(.vertical, 10)
                    rowDivider
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Alerts on close").font(.system(size: 13))
                        AlertsRadios()
                    }
                    .padding(.vertical, 10)
                    rowDivider
                    toggleRow("Hide FinderTerminal in Mission Control", $hideInMissionControl)
                }

                section("Appearance") {
                    accordionRow("Theme", expanded: $themesExpanded) {
                        VStack(spacing: 2) {
                            themeRow("Terminal.app Profile", ThemeSelection.profile.storageValue)
                            ForEach(BuiltInTheme.allCases) { t in
                                themeRow(t.rawValue, ThemeSelection.preset(t).storageValue)
                            }
                        }
                    }
                    rowDivider
                    accordionRow("Custom themes", expanded: $customExpanded) {
                        if customThemes.isEmpty {
                            // .secondary: tertiary measures 2.25:1 on this background.
                            Text("No custom themes yet.")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                        }
                        ForEach($customThemes) { $theme in
                            customThemeRow($theme)
                        }
                        Button(action: addTheme) {
                            HStack(spacing: 4) {
                                Image(systemName: "plus.circle")
                                Text(customThemes.isEmpty ? "Create Custom Theme" : "Add Theme")
                            }
                            .font(.caption)
                        }
                        .buttonStyle(PressedButtonStyle())
                        .padding(.top, 2)
                    }
                    rowDivider
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Text("Font size").font(.system(size: 13))
                            Spacer()
                            Text(fontSizeText)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        SettingsSlider(value: fontSizeStop, range: autoStop...AppSettings.fontSizes.upperBound,
                                       step: 1, name: "Font size", valueText: fontSizeText)
                    }
                    .padding(.vertical, 10)
                } footer: {
                    "Auto follows the Terminal.app profile size."
                }

                section("General") {
                    LoginItemRow()
                }

                section("Updates") {
                    toggleRow("Check for updates", $checkForUpdates)
                        .onChange(of: checkForUpdates) { _, on in
                            if on { UpdateChecker.shared.checkIfDue() }
                        }
                    rowDivider
                    HStack(spacing: 8) {
                        // .secondary, not .tertiary: this line carries the answer
                        // the user came for, and tertiary measures 2.25:1 on this
                        // background, under the 4.5:1 WCAG AA wants.
                        Text(updateStatus)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if let update = UpdateChecker.shared.available {
                            Button(action: { UpdateChecker.open(update.page) }) {
                                Text("Download").font(.caption)
                            }
                            .buttonStyle(PressedButtonStyle())
                        }
                        // Runs even with the switch off: asking is explicit.
                        Button(action: { Task { await UpdateChecker.shared.check() } }) {
                            Text("Check Now").font(.caption)
                        }
                        .buttonStyle(PressedButtonStyle())
                        .disabled(UpdateChecker.shared.status == .checking)
                    }
                    .padding(.vertical, 10)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(GeometryReader { geo in
                Color.clear.preference(key: ContentHeightKey.self, value: geo.size.height)
            })
        }
        .frame(minWidth: 420, minHeight: 260)
        .tint(AppColors.brand)
        .onPreferenceChange(ContentHeightKey.self) { height in
            if height > 0 { onContentHeight(height) }
        }
        .onChange(of: customThemes) { _, newValue in
            AppSettings.customThemes = newValue
        }
    }

    // MARK: Font size

    private var fontSizeText: String { fontSize <= 0 ? "Auto" : "\(Int(fontSize)) pt" }

    /// Auto is the slider's first stop, one step below the smallest size.
    private var autoStop: Double { AppSettings.fontSizes.lowerBound - 1 }

    private var fontSizeStop: Binding<Double> {
        Binding(get: { max(fontSize, autoStop) },
                set: { fontSize = $0 > autoStop ? $0 : 0 })
    }

    // MARK: Grouped layout (DockFolders pattern): a title, then one rounded card of rows

    private var rowDivider: some View {
        Divider().opacity(0.5)
    }

    /// Title above a rounded card; an optional hint sits under the card.
    private func section(_ title: String,
                         @ViewBuilder content: () -> some View,
                         footer: () -> String? = { nil }) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 13, weight: .semibold))
            VStack(alignment: .leading, spacing: 0) {
                content()
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.white.opacity(0.06)) }
            if let hint = footer() {
                Text(hint)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 4)
            }
        }
    }

    /// Label on the left, brandbook 7.2 switch on the right: scaled from its
    /// trailing edge so the drawn switch lands on the card's padding, in a row
    /// held to 16pt with the same 10pt above and below as every other row.
    private func toggleRow(_ label: String, _ isOn: Binding<Bool>,
                           tint: Color = AppColors.brand) -> some View {
        HStack(spacing: 8) {
            Text(label).font(.system(size: 13))
            Spacer()
            Toggle(label, isOn: isOn)
                .toggleStyle(.switch)
                .scaleEffect(0.55, anchor: .trailing)
                .tint(tint)
                .labelsHidden()
        }
        .frame(height: 16)
        .padding(.vertical, 10)
    }

    /// Brandbook 7.4 accordion, as one row of a card: a button header with a
    /// rotating chevron, content below when open.
    @ViewBuilder
    private func accordionRow(_ title: String, expanded: Binding<Bool>,
                              @ViewBuilder content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { expanded.wrappedValue.toggle() }
            } label: {
                HStack(spacing: 6) {
                    Text(title).font(.system(size: 13))
                    Spacer()
                    // Brandbook 7.4: chevron.right, turned 90 degrees when open.
                    Image(systemName: "chevron.right")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(expanded.wrappedValue ? 90 : 0))
                }
                .expandTapTarget()
            }
            .buttonStyle(.plain)
            .accessibilityValue(expanded.wrappedValue ? "Expanded" : "Collapsed")
            if expanded.wrappedValue {
                content()
            }
        }
        .padding(.vertical, 10)
    }

    /// The Updates line: the running version when there is nothing to report,
    /// and what was found when there is.
    private var updateStatus: String {
        let current = UpdateChecker.currentVersion
        switch UpdateChecker.shared.status {
        case .idle: return "Version \(current)"
        case .checking: return "Checking…"
        case .upToDate: return "Up to date, version \(current)"
        case .failed: return "Could not reach GitHub"
        case .available(let release): return "Version \(release.version) is available, you have \(current)"
        }
    }

    // MARK: Theme list row (brandbook 7.5: radius 6, brand hover background)

    private func themeRow(_ label: String, _ value: String) -> some View {
        let selected = themeSelection == value
        return ThemeRowButton(label: label, selected: selected) {
            themeSelection = value
        }
    }

    // MARK: Custom theme row (accordion per theme, edit + delete)

    @ViewBuilder
    private func customThemeRow(_ theme: Binding<CustomTheme>) -> some View {
        let t = theme.wrappedValue
        let isExpanded = expandedTheme == t.id
        let isActive = themeSelection == ThemeSelection.custom(t.id).storageValue
        VStack(alignment: .leading, spacing: 8) {
            // Brandbook 7.5, a row with tools at its right: the active theme is
            // the radio mark at the left, and a click on the mark uses the theme.
            // The pencil opens the colours, the trash deletes, both in the text
            // colour and always shown.
            HStack(spacing: 8) {
                Button {
                    themeSelection = ThemeSelection.custom(t.id).storageValue
                } label: {
                    Image(systemName: isActive ? "largecircle.fill.circle" : "circle")
                        .font(.system(size: 13))
                        .foregroundStyle(isActive ? AppColors.brand : Color.secondary)
                }
                .buttonStyle(PressedButtonStyle())
                .help(isActive ? "In use" : "Use this theme")
                .accessibilityLabel(isActive ? "\(t.name), in use" : "Use \(t.name)")
                Text(t.name)
                    .font(.system(size: 13))
                    .lineLimit(1)
                Spacer(minLength: 8)
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        expandedTheme = isExpanded ? nil : t.id
                    }
                } label: {
                    Image(systemName: "pencil")
                        .font(.system(size: 12))
                }
                .buttonStyle(PressedButtonStyle())
                .help(isExpanded ? "Close the colours" : "Edit the colours")
                .accessibilityLabel(isExpanded ? "Close the colours of \(t.name)" : "Edit the colours of \(t.name)")
                Button(action: { deleteTheme(t.id) }) {
                    Image(systemName: "trash")
                        .font(.system(size: 12))
                }
                .buttonStyle(PressedButtonStyle())
                .help("Delete this theme")
                .accessibilityLabel("Delete \(t.name)")
            }
            if isExpanded {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Name", text: theme.name)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 220)
                    colorRow("Background", theme.background)
                    colorRow("Text", theme.text)
                    colorRow("Cursor", theme.cursor)
                    colorRow("Selection", theme.selection)
                }
                .padding(.leading, 21)
                .padding(.bottom, 4)
            }
        }
        .padding(10)
        .background { RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.04)) }
    }

    private func addTheme() {
        let theme = CustomTheme.fresh(number: customThemes.count + 1)
        customThemes.append(theme)
        expandedTheme = theme.id
        themeSelection = ThemeSelection.custom(theme.id).storageValue
    }

    private func deleteTheme(_ id: UUID) {
        customThemes.removeAll { $0.id == id }
        if themeSelection == "custom:\(id.uuidString)" {
            themeSelection = ThemeSelection.profile.storageValue
        }
        if expandedTheme == id { expandedTheme = nil }
    }

    private func colorRow(_ label: String, _ hex: Binding<String>) -> some View {
        HStack {
            Text(label).font(.system(size: 13))
            Spacer()
            ColorPicker(label, selection: colorBinding(hex), supportsOpacity: true)
                .labelsHidden()
        }
        .frame(maxWidth: 220)
    }

    /// Bridge hex-string storage <-> SwiftUI Color for ColorPicker.
    private func colorBinding(_ hex: Binding<String>) -> Binding<Color> {
        Binding<Color>(
            get: { Color(nsColor: NSColor(hex: hex.wrappedValue) ?? .black) },
            set: { hex.wrappedValue = NSColor($0).hexString }
        )
    }
}

/// Brandbook 7.3 slider: 4pt capsule track, brand fill, 14pt knob (brand red,
/// Goran's spec), 20pt container, drag anywhere on the track. Drawn by hand, so VoiceOver
/// gets a real slider in its place.
private struct SettingsSlider: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let name: String
    let valueText: String

    var body: some View {
        GeometryReader { geo in
            let frac = (value - range.lowerBound) / (range.upperBound - range.lowerBound)
            let knobX = frac * (geo.size.width - 14)
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.gray.opacity(0.3))
                    .frame(height: 4)
                Capsule()
                    .fill(AppColors.brand)
                    .frame(width: knobX + 7, height: 4)
                Circle()
                    .fill(AppColors.brand)
                    .frame(width: 14, height: 14)
                    .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
                    .offset(x: knobX)
            }
            .frame(height: 20)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                let f = min(max(0, g.location.x / geo.size.width), 1)
                let raw = range.lowerBound + f * (range.upperBound - range.lowerBound)
                value = (raw / step).rounded() * step
            })
        }
        .frame(height: 20)
        .accessibilityRepresentation {
            Slider(value: $value, in: range, step: step) { Text(name) }
                .accessibilityValue(valueText)
        }
    }
}

/// One selectable theme row: brandbook 7.5, no hover (7.1), a checkmark on the
/// active row.
private struct ThemeRowButton: View {
    let label: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack {
                Text(label)
                    .font(.system(size: 13))
                Spacer()
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(AppColors.brand)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .expandTapTarget()
        }
        .buttonStyle(.plain)
    }
}

/// The General section's Open at Login: the login item, read again whenever the
/// window shows it, since the panel's footer switch can change it too.
private struct LoginItemRow: View {
    private let login = LaunchAtLogin.shared

    var body: some View {
        let isOn = login.isEnabled
        HStack(spacing: 8) {
            Text("Open at Login").font(.system(size: 13))
            Spacer()
            // A click goes through LaunchAtLogin.set; reading the state again below
            // changes nothing.
            Toggle("Open at Login", isOn: Binding(get: { isOn }, set: { login.set($0) }))
                .toggleStyle(.switch)
                .scaleEffect(0.55, anchor: .trailing)
                .tint(AppColors.brand)
                .labelsHidden()
        }
        .frame(height: 16)
        .padding(.vertical, 10)
        .onAppear { login.refresh() }
    }
}

/// Carries the settings content's natural height out to the window.
private struct ContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}
