<p align="center">
  <img src="Resources/icon.png" width="128" height="128" alt="Imperator FinderTerminal">
</p>

# Imperator FinderTerminal

A keyboard-triggered terminal that docks onto the frontmost **real** Finder window, the way
[sheru.app](https://sheru.app) does `⌘J`, but without replacing Finder. Finder stays untouched, so
every native view keeps working (icon, list, **column**, **gallery**). The app shrinks the Finder
window, attaches a themed terminal in the freed space, and keeps the two pointed at the same folder.

<p align="center">
  <img src="Resources/screenshot-menubar.png" width="340" alt="The menu bar panel">
  &nbsp;&nbsp;
  <img src="Resources/screenshot-settings.png" width="240" alt="The Settings window">
</p>

## Requirements

Requires macOS 14 or later, Apple silicon. Built and tested on macOS 26 and 27 only - older
versions are expected to work but have not been verified.

Install at your own risk. The app is not notarized and carries no Apple Developer signature, so
macOS cannot vouch for it. It is provided as is, with no warranty, under the MIT license.

## Install

Download the latest zip from
[Releases](https://github.com/goranimperator/imperator-finderterminal/releases), unzip, and move
`Imperator FinderTerminal.app` to `/Applications`.

The app is signed with a self-signed certificate and is not notarized, so Gatekeeper blocks the
first launch with "Apple could not verify ... is free of malware", offering only **Move to Trash**
and **Done**. Click **Done**, then clear the quarantine flag:

```bash
xattr -dr com.apple.quarantine "/Applications/Imperator FinderTerminal.app"
```

Type that line rather than copying it out of a chat window: a copied one can arrive with curly
quotes or a non-breaking space, and then `xattr` answers "No such file".

There is no Dock icon. The app lives in the menu bar.

## Permissions

Three grants in **System Settings ▸ Privacy & Security**, and one in **System Settings ▸
Notifications**. The app starts without any of them and degrades instead of failing, but the
docking only works once Accessibility is on.

| Permission | What breaks without it |
|---|---|
| **Accessibility** | No docking. The terminal falls back to one free-floating panel across the top of the screen, and the Finder window is never moved, resized or followed. |
| **Automation ▸ Finder** | No folder sync in either direction, no new Finder window for a terminal, and `⌘W` does not close a fullscreen window that has one. Prompted the first time you press the hotkey. |
| **Input Monitoring** | No warning before a close. `⌘W` and the red close button are intercepted so the terminal can ask before it goes away; without the grant the interception never fires. |
| **Notifications** | No notification when a newer release is out. The row in the menu bar panel still shows it. Asked the first time there is an update to report, never at first launch. |

macOS asks for Accessibility when the app starts without it. It shows no prompt for Input
Monitoring. Both have to be ticked by hand.

## Network

One request a day, and it is the only one the app makes: a `GET` to
`api.github.com/repos/goranimperator/imperator-finderterminal/releases/latest` to see whether a
newer release is out. It sends nothing but the app's name and version as the User-Agent GitHub
requires. No telemetry, no analytics, nothing about you or what you type. Turn it off in
**Settings ▸ Updates**.

## Use

Open a Finder window and press **`⌘⌥§`** (section key, top-left on an ISO keyboard). The Finder
window shrinks and the terminal takes the freed strip, opened in the folder Finder is showing. Press
the hotkey again to close it and give Finder its size back. With no Finder window open, the app
opens one and docks to it.

- **Two-way folder sync.** Click into another folder in Finder and the shell follows. `cd` in the
  shell and Finder follows. While a program runs in the terminal, the shell waits: it moves to the
  last folder you clicked when the program ends. A command you have started to type in zsh is
  still there after the move. In zsh's vi mode and in other shells it is erased.
- **Several windows and tabs.** Each Finder window can have a terminal of its own, and a terminal
  only follows and steers its own window. A window with tabs has one terminal. It goes along to the
  tab you choose, into that tab's folder. When you close a tab, it goes on with the next one.
- **Resize.** Drag the pill in the gap to resize both windows at once. Drag the terminal's outer
  edge to resize only the terminal.
- **Fullscreen.** A Finder window in native fullscreen docks the same way as a normal one.
- **Keyboard shortcuts.** The ones Terminal.app uses work inside the terminal: `⌘C`, `⌘V`, `⌘X`,
  `⌘A`, `⌘K` to clear the screen and the scrollback, `⌘F` to find with `⌘G` / `⌘⇧G` for the next
  and previous match, and `⌘+` / `⌘-` / `⌘0` for the font size. The scrollback keeps 10,000 lines.
- **Minimize.** Minimizing the Finder window fades the terminal out with the Dock animation, and
  brings it back on restore.
- **Closing.** Closing a Finder window that has a terminal attached asks first, and names the
  programs that still run in it. Cancel keeps the window and the folder. `exit` in the shell closes
  the terminal and leaves the window open. **Quit** asks first when a program still runs in a
  terminal.
- **Updates.** Once a day the app asks GitHub whether a newer release is out. A newer version
  shows as a row in the menu bar panel and as one notification, and both open the release page.
  Installing is manual: the download arrives quarantined like the first one did, so run the
  `xattr` command above again. Turn the check off in **Settings ▸ Updates**.

Everything else lives behind the menu bar icon: theme, custom themes, keyboard shortcut, font size,
dock side (top / right / bottom / left), which window keeps focus when the terminal opens, whether
the close warning always shows or only when a process is running, whether the terminal is hidden
in Mission Control so only the Finder window appears there, whether it opens at login, and whether
the app checks for updates. The keyboard shortcut is the red button showing the keys: click it,
then press the new combination (Esc cancels). It needs `⌘`, `⌥` or `⌃`. If another app keeps the
combination to itself, a line under the button says so.

## Theme

By default the terminal reads your **Terminal.app default profile**: background, text, cursor and
selection colors, all 16 ANSI colors, font and line spacing. Settings has 19 other themes, ten of
them named after Terminal.app's own. You can also make themes with your own colors, and set the
font size.

## Why not a real Finder extension?

macOS exposes **no API to embed a view inside a Finder window**. A Finder extension (`FIFinderSync`)
can only add a toolbar button, a right-click menu, sidebar icons and file badges, never a panel or
a terminal. So the terminal cannot live *inside* Finder. This app is the closest thing that keeps
the real Finder: a separate window, anchored to the Finder window and moved with it.

## How it works

- **Background menu-bar app** (`LSUIElement`, no Dock icon). One package dependency,
  [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm), pinned to an exact version in `Package.swift`.
- The folder of a Finder window is read and changed over Apple events. New windows are opened that
  way too, and fullscreen ones closed. Position, size and fullscreen state are read and written over
  the Accessibility API, and an `AXObserver` reports moves, resizes, minimize, fullscreen
  transitions and closes.
- The panel follows the Finder window from a `CADisplayLink`, one apply per frame, and pauses when
  nothing moves. While you drag the Finder window by hand, the panel rides the mouse and starts the
  moment the window server reports the window moved, instead of waiting for Accessibility. It is on
  screen only when its Finder window is: not while the window is minimized, hidden with `⌘H` or on
  another space. The Finder window gets its original size back when the terminal closes.
- **Fullscreen** is the one case where Accessibility writes are dropped by the system. Room is made
  with a private SkyLight call (`SLSSpaceSetEdgeReservation`) that reserves a strip of the fullscreen
  space. Every symbol is resolved at runtime, so a macOS release that removes it degrades to "no
  fullscreen docking" instead of crashing.
- **Folder sync** works because the shell is spawned with `TERM_PROGRAM=Apple_Terminal`. The
  system's own zsh and bash settings then report the folder at every prompt (OSC 7). Each terminal
  knows the folder it is in, so a report of that same folder is not sent back to Finder.

## Build

```bash
make install
```

Builds release, kills the running copy, installs to `/Applications` and launches. Other targets:

```bash
make
```

```bash
make test
```

```bash
make clean
```

`make test` runs the unit tests for the parts that need no window and no Finder. `make` and
`make install` both call `./build.sh`, which compiles with SwiftPM, assembles the bundle and
codesigns it with the local `Imperator Dev` identity so macOS keeps the permission grants across
rebuilds. Override with `CODESIGN_IDENTITY=... ./build.sh`. A release build also has the hardened
runtime: no other program can load its code into the app and use the app's permissions.

The build stamps the binary `sdk 26.0` while leaving the minimum at macOS 14. AppKit chooses which
generation of every control to draw from that stamp, and SwiftPM otherwise writes the deployment
target there, which made the app draw macOS 14 era controls on macOS 27.

The stamp is 26.0 rather than the newest installed SDK on purpose. Stamped 27.0, every hosted
SwiftUI view in the app redraws once from an `@AppStorage` change and then stops: the value is
written and acted on, but every radio and switch keeps showing whatever the first change left. The
panel and the switches render byte-identically under 26.0 and 27.0, so the newer stamp buys nothing
here. Override with `SDK_VERSION=... ./build.sh`.

Check the stamp with:

```bash
otool -l "build/Imperator FinderTerminal.app/Contents/MacOS/FinderTerminal" \
    | awk '/LC_BUILD_VERSION/,/^$/' | grep -E "minos|sdk"
```

Building needs Xcode, not only the Command Line Tools, and network access on the first build so
SwiftPM can fetch SwiftTerm. SwiftTerm compiles its Metal shader at run time, so the Metal
Toolchain download that macOS 27 made separate is not needed.

## Release

Build a distributable zip without touching git or the remote:

```bash
make dist VERSION=x.y.z
```

Cut a full release, which bumps `Info.plist`, commits, tags the version, pushes, and publishes a GitHub
release with the zip attached:

```bash
make release VERSION=x.y.z
```

Requires the [GitHub CLI](https://cli.github.com) (`brew install gh`, then `gh auth login`).
Everything is checked before anything changes: a clean working tree, the branch `main`, a version
`x.y.z` or `x.y.z.w` newer than the last tag, `gh` signed in, and neither the tag nor the release
already there. The `check-version` and `release` targets live in `imperator.mk`, the release part
every Imperator app shares. Tags are `v` plus the version (`v1.0.0`, or `v1.0.0.1` for a small
fix); the app name lives in the release title.
`CFBundleVersion` is the commit count including the release commit itself. Released builds carry the
same `Imperator Dev` signature as local ones, so the permission grants survive an update.

```bash
make readme-screenshot
```

Replaces the two pictures at the top with the real panel and the real Settings window, each captured
from its own window. The copy it starts sets up no hotkey and no terminal. The terminal that runs it
needs Screen Recording permission.

## Layout

| Path | Role |
|---|---|
| `Sources/FinderTerminal/AppDelegate.swift` | Menu bar item, hotkey, per-window terminals, settings fan-out |
| `Sources/FinderTerminal/DockedTerminal.swift` | One Finder window plus its terminal: docking, following, resizing, teardown |
| `Sources/FinderTerminal/EdgeDrag.swift` | A dragged edge: from mouse movement to whole points |
| `Sources/FinderTerminal/WindowTracker.swift` | Accessibility reads and writes, window notifications |
| `Sources/FinderTerminal/TerminalPanel.swift` | The terminal window: geometry, fades, key equivalents |
| `Sources/FinderTerminal/TerminalSession.swift` | SwiftTerm view, shell process, folder sync |
| `Sources/FinderTerminal/ClipboardGuard.swift` | Keeps programs in the terminal from reading the clipboard |
| `Sources/FinderTerminal/SpaceReservation.swift` | Private SkyLight calls for fullscreen spaces |
| `Sources/FinderTerminal/CloseGuard.swift` | Event tap for `⌘W`, close button and minimize |
| `Sources/FinderTerminal/FinderBridge.swift` | Apple events to and from Finder |
| `Sources/FinderTerminal/TerminalTheme.swift` | Terminal.app profile decoding and presets |
| `Sources/FinderTerminal/Hotkey.swift` | Carbon global hotkey registration |
| `Sources/FinderTerminal/PathUtil.swift` | Folder paths: one form to compare, a shell's folder report, quoting |
| `Sources/FinderTerminal/MenuBarPanel.swift` | The menu bar panel itself: surface, corner, placement, dismissal |
| `Sources/FinderTerminal/StatusItemIcon.swift` | The app's glyph, drawn in code, for the menu bar item and the panel header |
| `Sources/FinderTerminal/PopoverView.swift`, `SettingsView.swift` | Menu bar panel content, Settings window, About |
| `Sources/FinderTerminal/Settings.swift` | `UserDefaults` keys, dock sides, theme model |
| `Sources/FinderTerminal/UpdateChecker.swift` | The daily GitHub release check and its notification |
| `Sources/FinderTerminal/URL+FileSystemPath.swift` | `URL.fileSystemPath`: a path as the old `path` property gave it, decoded and with no trailing slash |
| `Sources/FinderTerminal/DevRemote.swift` | Headless control for verification, debug builds only |
| `Sources/FinderTerminal/main.swift` | Entry point |
| `Tests/FinderTerminalTests/` | Unit tests: paths, dragged edges, shortcuts, warnings, themes, colors, version numbers |

## Known limits

- **Multi-monitor.** Tested with one display only.
- **Other shells.** Tested with zsh and bash. A shell that does not report its folder (OSC 7)
  follows Finder, but Finder does not follow it.
- **A shell inside the shell.** The app follows the shell it started. In tmux, in `sudo -s` or over
  ssh, a click in Finder does not move the inner shell.
- **Clipboard.** A program in the terminal can put text on the clipboard (OSC 52). It cannot read it.
- **Folder names with control characters** are skipped: the shell stays where it is.
- **Mission Control** shows the Finder window and the terminal as two tiles. macOS has no
  cross-app window grouping, so they cannot be merged into one, but Settings can keep the terminal
  out of the overview entirely, which leaves the Finder window there alone. Off by default.
- **Closing in fullscreen.** macOS does not resize a fullscreen window. If you open a terminal, make
  the window fullscreen and then press ⌘W or quit the app there, the window keeps the smaller size
  that made room for the terminal.
- **Private API.** Fullscreen docking depends on SkyLight and may stop working on a future macOS.
  One private Accessibility call tells Finder's windows and tabs apart. Without it the app goes by
  their position and size, which tabs share. Everything else uses public API.
- Not sandboxed, so not App Store material. It needs to spawn a PTY, send Apple events and use the
  Accessibility API.

## Not yet built

An optional `FIFinderSync` toolbar button and "Open terminal here" contextual item, and a terminal
that opens in the size it had last time.

## Third-party

[SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) by Miguel de Icaza, MIT licensed, used
unmodified at v1.99.6 through Swift Package Manager. It was vendored with two local patches (reverse
video swaps the default colors instead of inverting them, and the scroll indicator fades out when
nothing is scrolling) until upstream shipped both fixes itself.

## License

[MIT](LICENSE) &copy; Goran Imperator
