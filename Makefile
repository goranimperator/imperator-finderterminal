APP_NAME = Imperator FinderTerminal
BUNDLE   = build/$(APP_NAME).app
DIST     = dist
ZIP      = $(DIST)/Imperator-FinderTerminal-$(VERSION).zip
# What the release being cut changes, the lead of its notes. Replace it for each
# release; NOTES="..." on the command line overrides it.
NOTES ?= A folder change in Finder no longer types into a program that runs in the terminal, \
and a program there can no longer read your clipboard. Each terminal follows its own Finder \
window and the tab you choose in it. A Finder window gets its full size back before it closes, \
so the folder opens at that size again. Quit asks first when a program still runs in a terminal. \
The scrollback keeps 10,000 lines, up from 500. Other programs can no longer load code into the \
app and use its permissions.
# The GitHub release notes; `release` and `check-version` come from imperator.mk.
# strip puts one space between the lead and the rest, and none when NOTES is empty.
RELEASE_NOTES = $(strip $(NOTES) A keyboard-triggered terminal that docks beside the frontmost real Finder window. Requires macOS 14 or later, Apple silicon; built and tested on macOS 26 and 27 only. Accessibility, Automation and Input Monitoring have to be granted in System Settings. Self-signed and not notarized, so Gatekeeper blocks the first launch, offering only Move to Trash and Done: click Done, then run \`xattr -dr com.apple.quarantine \"/Applications/$(APP_NAME).app\"\`. A downloaded update meets the same prompt, so run it again after updating.)

.PHONY: all release-build test install clean dist readme-screenshot

# Everything routes through build.sh -- it is the single build recipe.
all:
	./build.sh

release-build:
	./build.sh release

test:
	swift test

install: release-build
	@killall FinderTerminal 2>/dev/null || true
	@for i in 1 2 3 4 5 6 7 8 9 10; do pgrep -x FinderTerminal >/dev/null || break; sleep 0.3; done
	rm -rf "/Applications/$(APP_NAME).app"
	cp -R "$(BUNDLE)" "/Applications/$(APP_NAME).app"
	open "/Applications/$(APP_NAME).app"
	@echo "Installed: /Applications/$(APP_NAME).app"

clean:
	rm -rf build .build

# Replace the README's two pictures with the real panel and the real Settings
# window, each captured from its own window. The copy started here opens the
# panel, then Settings, and sets up nothing else: no hotkey, no terminal, no
# update check. The terminal that runs it needs Screen Recording, because
# screencapture -l does the capture.
readme-screenshot: release-build
	@"$(BUNDLE)/Contents/MacOS/FinderTerminal" --readme-screenshot > build/readme-shot.log & \
	pid=$$!; \
	for i in $$(seq 1 20); do sleep 0.5; grep -q panel-window build/readme-shot.log && break; done; \
	win=$$(sed -n 's/^panel-window //p' build/readme-shot.log); \
	if [ -z "$$win" ]; then kill $$pid; echo "no panel window reported"; exit 1; fi; \
	screencapture -x -o -l $$win Resources/screenshot-menubar.png; \
	for i in $$(seq 1 20); do sleep 0.5; grep -q settings-window build/readme-shot.log && break; done; \
	set=$$(sed -n 's/^settings-window //p' build/readme-shot.log); \
	if [ -z "$$set" ]; then kill $$pid; echo "no settings window reported"; exit 1; fi; \
	screencapture -x -o -l $$set Resources/screenshot-settings.png; \
	kill $$pid; \
	echo "Saved: Resources/screenshot-menubar.png (window $$win), Resources/screenshot-settings.png (window $$set)"

# Build a distributable zip. Signed with the same "Imperator Dev" identity as a
# local build: the designated requirement then pins that certificate instead of
# the binary's hash, so the Accessibility and Input Monitoring grants survive an
# update. Ad-hoc signing would reset all three permissions on every version.
# Touches nothing in git, nothing on the remote.
dist: check-version release-build
	@mkdir -p $(DIST)
	rm -f "$(ZIP)"
	# Stamp the version into the built bundle, not the source: a test zip then
	# reports the version it will ship as, without dirtying the working tree.
	/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $(VERSION)" "$(BUNDLE)/Contents/Info.plist"
	/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $(BUILD_NUMBER)" "$(BUNDLE)/Contents/Info.plist"
	codesign --force --options runtime --sign "$${CODESIGN_IDENTITY:-Imperator Dev}" \
		--entitlements Resources/FinderTerminal.entitlements "$(BUNDLE)"
	ditto -c -k --sequesterRsrc --keepParent "$(BUNDLE)" "$(ZIP)"
	@echo "Packaged: $(ZIP)"

include imperator.mk
