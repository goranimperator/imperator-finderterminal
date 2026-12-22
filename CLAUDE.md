# CLAUDE.md

Guidance for Claude Code (claude.ai/code) when working in this repository.

## Build & Run

```bash
make install                  # Release build, kill old process, install to /Applications, launch
make                          # Debug build into build/
make test                     # Unit tests (swift test)
make clean                    # Remove build/ and .build/
make dist VERSION=x.y.z       # Build + zip to dist/ -- no git or remote writes
make release VERSION=x.y.z    # Bump Info.plist, commit, tag, push, publish GitHub release
make readme-screenshot        # Retake the README's panel and Settings pictures
```

Everything routes through `build.sh`: SwiftPM compile, bundle assembly, codesign. Use
`make install` after code changes: it kills the running copy first, which is required, because a
stale process keeps the old event tap alive.

**Every release goes through the README first.** Not only the first one. Diff
`$(git describe --tags --abbrev=0)..HEAD` and correct what the release made untrue: a new setting
belongs in the settings list, a limitation the release lifted belongs in Known limits, a new source
file belongs in the layout table. Version numbers in command examples stay `x.y.z`, never a real
version, since they read as a claim about the app otherwise. v1.0.2 shipped with Known limits still
saying the terminal could not be kept out of Mission Control, which is the thing that release added.
The `imperator-release` skill has the full checklist.

`check-version` and `release` come from `imperator.mk`, the release part every Imperator app
shares, copied from the brandbook (`docs/drafts/templates/imperator.mk` in
`imperator-apps-brandbook`); change it there, not here. It needs `gh` signed in and refuses a dirty
tree, a branch other than `main`, a version that is not `x.y.z` or `x.y.z.w` or not newer than the
last tag, and a tag or release that already exists. Tags are `v` plus the version (`v1.0.0`, or
`v1.0.0.1` for a small fix); the app name lives in the release title. `CFBundleVersion` is the
commit count INCLUDING the release commit (`RELEASE_BUILD_NUMBER` in `imperator.mk`), since that
commit does not exist yet when the target stamps the number. `NOTES="..."` still adds a lead
sentence to the release notes (`RELEASE_NOTES` in the Makefile).

`make readme-screenshot` starts a second copy with `--readme-screenshot`, which opens the panel and
then Settings and prints their window numbers; it sets up no hotkey, no terminal, no observers and no
update check, so it can run beside the installed app.

## Signing

`build.sh` signs with the local self-signed `Imperator Dev` identity (override with
`CODESIGN_IDENTITY=...`). Released builds use the same identity on purpose: the designated
requirement pins that certificate rather than the binary hash, so the Accessibility, Automation and
Input Monitoring grants survive an update. Ad-hoc signing would reset all three on every version.
The app is not notarized, so Gatekeeper blocks the first launch on any machine either way.

Release builds have the hardened runtime (`--options runtime`, in `build.sh` and in `make dist`).
Without it any program could start the app with its own library inside and use those three grants.
Debug builds go without it, so a debugger can attach. The runtime also asks for an entitlement
before a program in the terminal may use Apple events; the app has that one.

## Architecture

Background menu-bar app (`LSUIElement`), AppKit with SwiftUI for the menu bar panel, Settings
and About.
One terminal per Finder window, found by its `CGWindowID`.

| File | Role |
|------|------|
| `AppDelegate.swift` | Menu bar item, hotkey, terminal registry, settings fan-out, top-of-screen fallback panel |
| `DockedTerminal.swift` | One Finder window and its terminal: docking, following, resizing, teardown |
| `EdgeDrag.swift` | A dragged edge, mouse movement to whole points (unit tested) |
| `WindowTracker.swift` | Accessibility reads/writes plus `AXObserver` notifications |
| `TerminalPanel.swift` | The terminal window: geometry, fades, key equivalents, sheets |
| `TerminalSession.swift` | SwiftTerm view, shell process, OSC 7 folder sync |
| `ClipboardGuard.swift` | Stands in as SwiftTerm's `terminalDelegate`; refuses clipboard reads (OSC 52) |
| `SpaceReservation.swift` | Private SkyLight calls, the only way to free room in a fullscreen space |
| `CloseGuard.swift` | CGEventTap for ⌘W, the close button and minimize starts; on only while a terminal is open |
| `FinderBridge.swift` | Apple events to and from Finder |
| `TerminalTheme.swift` | Terminal.app profile decoding and the bundled presets |
| `MenuBarPanel.swift` | The menu bar panel itself: surface, corner, placement, dismissal |
| `UpdateChecker.swift` | The daily GitHub release check, its panel row and its notification |
| `PopoverView.swift`, `SettingsView.swift`, `Settings.swift` | Panel content, Settings window, About, `@AppStorage` |

Key constraints learned the hard way, do not undo them:

- SwiftTerm is a plain SPM dependency pinned with `exact:` in `Package.swift`, no local patches. It
  was vendored through v1.14.0 for two patches (reverse video, auto-hiding scroller); v1.99.x fixed
  both upstream, so the copy is gone. From v1.99 `LocalProcessTerminalViewDelegate` is `@MainActor`,
  which makes `TerminalSession` main-actor-isolated; `AppDelegate` and `DockedTerminal` are
  `@MainActor` to match, and `main.swift` enters through `MainActor.assumeIsolated`. Bump the pin
  deliberately and re-check reverse video (`printf '\e[7m x \e[0m'`) and the scroller after.
- `ClipboardGuard` forwards every other `TerminalViewDelegate` method to the view. Keys do not pass
  it: SwiftTerm gives them to the shell itself, and has no hook for them. After
  a SwiftTerm bump, compare its methods with the protocol: one the protocol gives a default is
  silently lost here, and the build says nothing.
- Nothing is typed into the terminal unless the shell itself has it (`shellHasTerminal`:
  `tcgetpgrp` on the pty equals the shell's pid). `cd '...'` typed while vim was open went into the
  file and deleted the line under the cursor. A folder change that comes at another time waits in
  `pendingDir`. A path with a control character is never typed: Ctrl-U in a folder's name let the
  rest of the name run as a command.
- A line the user has started on is put aside with Esc-q before our `cd` (zsh's `push-line`, it
  comes back at the next prompt), but only when `askShell` got a yes from a zsh of its own: in vi
  mode Esc-q broke the `cd` (measured). That question runs the user's `.zshrc`, so it waits for the
  first key in a terminal. Without the yes the line is erased with Ctrl-E Ctrl-U: in bash, Ctrl-U
  alone takes only what is before the cursor.
- `RegisterEventHotKey` answers yes to an ordinary request even when another app has the shortcut
  exclusively and no press will come (measured). `Hotkey.register` asks for it exclusively first,
  for the answer only.
- A folder report (OSC 7) counts only when its host is this Mac (`PathUtil.folder`): over ssh the
  far shell reports its own folders, and Finder went to whatever had that path here. The host is
  compared with the name the Mac had when the shell started as well as the one it has now, since
  the shell keeps the first one. Two different paths can be one folder (a link, another letter
  case), so a difference is checked with `isSameFolder`, off the main thread, before anything moves.
- `onDisappear` does not come when a panel or window closes, since the view stays inside it. What
  has to end with the window listens for `NSWindow.willCloseNotification`.
- The app target builds in Swift 6 language mode with the Xcode 27 template settings in
  `Package.swift`: main actor by default, `NonisolatedNonsendingByDefault`,
  `InferIsolatedConformances` and `MemberImportVisibility`. SwiftTerm keeps its own mode. Swift 6
  also checks isolation at run time: a closure the compiler takes for main actor code stops the
  app when something calls it off the main thread, and the build gives no warning. So what runs
  off main says so. The Finder Apple events are isolated to the `FinderQueue` global actor, whose
  executor is the bridge's serial queue. `StatusItemIcon` is `nonisolated`, because AppKit may
  call an image's drawing handler on any thread. The `UserDefaults.didChangeNotification`
  observer uses the `.main` queue, because that notification arrives on whichever thread wrote a
  default (measured). The event tap, the AX observer and the Carbon hotkey are main run loop
  sources; the `NSAnimationContext` completion and the app activation notifications were measured
  on the main thread, and distributed notifications are documented to arrive there. A main actor
  class with no `deinit` of its own checks that its last release happens on main.
- Apple events to Finder run only on `FinderBridge`'s private serial queue, never on the main thread
  (15-35 ms each; the close-guard event tap shares the main run loop, so a stall there delays
  keystrokes in every app). `NSAppleScript` is created and run on that queue only.
- Accessibility position/size writes are dropped inside a native fullscreen space. Room is made with
  `SLSSpaceSetEdgeReservation`, and the inset must be **whole points**: a fractional value collapses
  the space.
- Every end of a terminal goes through `DockedTerminal.finish`, and the window gets its size back
  there BEFORE it closes. Finder stores the size a window had when it closed and opens the folder in
  that size the next time (measured: closed at 320 points, opened again at 320).
- A dock goes through `AppDelegate.dock(_:to:)`, the one place that checks that the window has no
  terminal, on the same `WindowTracker` that is then docked to. Two terminals on one window both
  take their room from it. A window we open ourselves is found by its number and not as "the front
  one": Finder's `id` of a window IS its `CGWindowID` (measured).
- Finder makes a window of every tab, all with the same frame, and only the chosen one is on screen
  and in `AXWindows`. A terminal belongs to the window the tabs share: `followTab` moves it to the
  tab that comes forward, so `DockedTerminal.windowID` changes. That is also why windows are told
  apart by `_AXUIElementGetWindow` and not by frame. The red button closes only the tab in front
  (macOS 27.3). Merge All Windows is reported by nothing at all. The tab that takes over from a
  closed one is looked for only among the windows that were there when it closed: a new window opens
  in the same place, and once it got the closed one's terminal. In fullscreen the tab bar is not
  among the window's own parts but a step further in, with the toolbar (`WindowTracker.hasTabs`).
- Folder sync is per window. A question about a window that we are just then sending somewhere is
  answered with nil, since the answer is old. The shell moves only when Finder's folder has changed
  since the last question: Finder cannot show every folder a shell can be in, and each time the
  terminal got the keyboard it would have been thrown out of such a folder.
- The event tap and the mouse monitors run only while a terminal is open (`AppDelegate.watchInput`).
  macOS reports a tap that we switched off ourselves as `tapDisabledByUserInput` too, so `CloseGuard`
  switches it back on only while there is something to guard.
- Finder has applied an Accessibility resize by the time the write returns (about 23 ms, measured).
  Read the frame BEFORE the write and wait for it to differ; read after, the wait runs its whole
  0.15 s on the main thread, and every key on the Mac waits with it.
- Finder's windows can go without a "destroyed" notification: when it is hidden, quits or crashes.
  `AppDelegate.appCameOrWent` listens for those.
- Fullscreen transitions emit a false "window destroyed" notification. Verify with
  `WindowTracker.exists` before tearing a terminal down. When a tab is closed, the notification is
  true but the window goes on with another tab, and once in 41 closings that tab was not found at
  the first try. So `windowWasClosed` looks again for 0.3 s before anything ends.
- A fullscreen transition reports its size only once, and in 1 of 24 the terminal missed that and
  stayed below the screen. So `followFullScreen` is asked again when the active space changes. That
  comes about 0.5 s later, and then the frame and the space are in place, in and out (measured). A
  window on its way is on no space at all: a panel that `spaceChanged` hides is looked at again for
  1.6 s. In and out again within 0.7 to 0.9 s left it hidden for good.
- A fullscreen window takes no size from us, and macOS brings it back in the size it had before,
  short of what its terminal had taken. So a terminal that ends in there leaves that amount in
  `AppDelegate.owedRoom`, and the window gets it once it has left. At the space change itself Finder
  did not list the window yet in 6 of 9 (measured), so `payBackRoom` looks again for 1.2 s. Then it
  lets go: paid much later, it would change a size the user has chosen since. A window that closes in
  there, or an app that quits then, cannot be paid (Known limits in the README). The close button
  in there answers yes to a press through Accessibility and does nothing, so Finder is told to close
  the window (`FinderBridge.close`).
- `killall`, and with it `make install`, sends SIGTERM, and AppKit runs no `applicationWillTerminate`
  for it. `AppDelegate.endOnSignal` does the same work then. Its handler is an empty function and
  must not become `SIG_IGN`: an ignored signal is ignored by every shell and program started from
  the app too, and then `kill` ends nothing in the terminal.
- The event tap reads ⌘W and ⌘M from the keyboard layout and not from the key code. On a French
  keyboard, key code 13 is Z, and ⌘Z was taken for ⌘W.
- The panel follows from a `CADisplayLink` that pauses when idle. Drags are coalesced to one apply
  per frame. A resize ends in that tick, when the button is up: the drag handles are in our own
  panel, so the global mouse monitors never see their events.
- `UpdateChecker` makes the app's **only** network request: one `GET` a day to
  `api.github.com/repos/goranimperator/imperator-finderterminal/releases/latest`, carrying nothing
  but the app's name and version as the User-Agent GitHub requires. Do not widen what it sends, do
  not add a second request, and do not delete it as "network code nobody asked for": it is a
  deliberate feature with a switch in Settings and a README section describing it. Its three
  `UserDefaults` keys (`checkForUpdates`, `lastUpdateCheck`, `notifiedUpdateVersion`) are
  deliberately not `ft.`-prefixed: every Imperator app uses the same three names, so one set of
  verification commands works across all of them.
- `LSUIElement` apps have no menu bar, so every terminal shortcut is routed in
  `performKeyEquivalent`: ⌘C/⌘V/⌘X/⌘A, plus ⌘K, ⌘F, ⌘G/⌘⇧G and ⌘+/⌘-/⌘0. SwiftTerm publishes find
  only as `performTextFinderAction(_:)`, which reads the action off a menu item's `tag`, so the
  panel builds an `NSMenuItem` to hand it one. Match on `charactersIgnoringModifiers`, never on
  `keyCode`: on Goran's Swedish layout ⌘+ is keyCode 27 and keyCode 24 is a dead accent.
- `build.sh` stamps `sdk 26.0`, not the newest installed SDK. Do not "upgrade" it. Stamped `27.0`,
  every `NSHostingView` in the app redraws **once** from an `@AppStorage` change and then stops for
  the rest of the process: the value is written and acted on, the owning view's body runs with the
  new value, and its children are never asked for a body again. It hits the Settings window as much
  as the menu bar panel; `SettingsView` only looks healthy because its `GeometryReader` preference
  loop forces a layout pass every time. Stamped `15.0` or `26.0` the same binary tracks every click,
  and the panel and switches render byte-identically under `26.0` and `27.0`. Ruled out one at a
  time: the panel's window traits, the effect view, when the hosting view is built, `CloseGuard`'s
  tap, the pre-warmed SwiftTerm session, the hotkey, the status item, the dark appearance and the
  accent override. A standalone SwiftUI app stamped `27.0` keeps redrawing with all of those, so the
  trigger is the stamp plus something still unnamed here. Reproduce it by building
  `SDK_VERSION=27.0 ./build.sh` and clicking a Position radio twice. Retested on macOS 27.2 with SDK
  27.2: still there (a harness that writes the setting six times saw every write redrawn under the
  26.0 stamp and only the first under 27.2). Retest on each new SDK before moving the pin.

## Debug tooling

`DevRemote` (distributed notifications: `toggle`, `snapshot`, `exec`, `probe`), `devProbe`,
`devSnapshot` and `devLog` are wrapped in `#if DEBUG` and do not exist in a release build. Keep it
that way: `exec` types into the user's shell, and this app holds Accessibility, Automation and Input
Monitoring grants that a caller would otherwise borrow for free. Headless verification therefore
runs against a debug build.

## Brand Guidelines

Follows the Imperator Apps BrandBook (`github.com/goranimperator/imperator-apps-brandbook`):

- Brand color `#A01818` (`AppColors.brand`)
- Dark mode forced: `NSApp.appearance = NSAppearance(named: .darkAqua)`
- Accent override: `UserDefaults.standard.set(0, forKey: "AppleAccentColor")`
- Bundle ID `com.goranimperator.ImperatorFinderTerminal`
- About panel keeps `© 1986-<year> Goran Imperator`; `NSHumanReadableCopyright` in `Info.plist`
  matches the MIT LICENSE instead. The two differ on purpose.
- English everywhere user-facing: UI text, README, release notes, tag messages, commit messages

## Git

- `origin` -> `git@github.com:goranimperator/imperator-finderterminal.git` (the GitHub slug has no
  hyphen before "terminal", the local directory does; GitHub's name wins)
- Never commit or push without Goran saying so in that message
