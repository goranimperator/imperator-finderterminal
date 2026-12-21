# imperator.mk: the release part that is the same in every Imperator app.
# Generated from the brandbook (brandbook version stamped in CLAUDE.md). Do not edit in an app:
# change the brandbook template and run the brandbook sync instead; the check compares this file.
#
# The app's Makefile defines, before the include:
#   APP_NAME   display name, for example "Imperator AirDrop"
#   ZIP        path of the distributable zip, for example dist/Imperator-AirDrop-$(VERSION).zip
#   dist       a target that builds and packages the zip (the app's own build)
# and may define:
#   PLIST               path of Info.plist (default Resources/Info.plist)
#   RELEASE_PLISTS      every Info.plist the release stamps, for an app that ships an
#                       extension with its own (default $(PLIST))
#   RELEASE_NOTES       the GitHub release notes text, on one line
#   RELEASE_NOTES_FILE  a Markdown file with the release notes; used instead of
#                       RELEASE_NOTES when it is set (paragraphs and quotes survive)
#   RELEASE_BRANCH      the branch releases are cut from (default main)
#   RELEASE_SOURCES     the folders the build compiles or copies into the app, where an
#                       untracked file would ship without being in the tag
#                       (default Sources Resources)

PLIST ?= Resources/Info.plist
RELEASE_PLISTS ?= $(PLIST)
RELEASE_BRANCH ?= main
RELEASE_SOURCES ?= Sources Resources
BUILD_NUMBER ?= $(shell git rev-list --count HEAD)
# `release` commits before it tags, but every variable here expands first, so the tagged build needs
# the count plus that commit. Without the +1 the shipped bundle claims to be one build older than it is.
# `dist` commits nothing, so the plain count is correct there.
RELEASE_BUILD_NUMBER ?= $(shell echo $$(( $(shell git rev-list --count HEAD) + 1 )))

ifdef RELEASE_NOTES_FILE
NOTES_ARG = --notes-file "$(RELEASE_NOTES_FILE)"
else
NOTES_ARG = --notes "$(RELEASE_NOTES)"
endif

.PHONY: check-version release

check-version:
	@test -n "$(VERSION)" || { echo "Usage: make $(MAKECMDGOALS) VERSION=1.0.0"; exit 1; }

# Bump version, commit, tag, push, publish the GitHub release with the zip attached.
release: check-version
	@git diff --quiet && git diff --cached --quiet || { echo "Working tree dirty -- commit first."; exit 1; }
	@test -z "$$(git ls-files --others --exclude-standard -- $(RELEASE_SOURCES))" || \
		{ echo "Untracked files in $(RELEASE_SOURCES) would ship in the zip but not in the tag: commit or remove them."; exit 1; }
	@test "$$(git rev-parse --abbrev-ref HEAD)" = "$(RELEASE_BRANCH)" || \
		{ echo "On $$(git rev-parse --abbrev-ref HEAD), not $(RELEASE_BRANCH). Releases are cut from $(RELEASE_BRANCH)."; exit 1; }
	@echo "$(VERSION)" | grep -Eq '^[0-9]+\.[0-9]+\.[0-9]+(\.[0-9]+)?$$' || { echo "VERSION must be x.y.z or x.y.z.w, no leading v."; exit 1; }
	@git fetch --tags --quiet origin
	@if git rev-parse -q --verify "refs/tags/v$(VERSION)" >/dev/null; then echo "Tag v$(VERSION) already exists."; exit 1; fi
	@newest=$$(git tag -l 'v*' | sed 's/^v//' | sort -t. -k1,1n -k2,2n -k3,3n -k4,4n | tail -1); \
	  if [ -n "$$newest" ] && [ "$$(printf '%s\n%s\n' "$$newest" "$(VERSION)" | sort -t. -k1,1n -k2,2n -k3,3n -k4,4n | tail -1)" != "$(VERSION)" ]; then \
	    echo "VERSION $(VERSION) is not newer than $$newest."; exit 1; fi
	@gh auth status >/dev/null 2>&1 || { echo "gh is not signed in: run gh auth login."; exit 1; }
	@if gh release view "v$(VERSION)" >/dev/null 2>&1; then echo "Release v$(VERSION) already published."; exit 1; fi
	for p in $(RELEASE_PLISTS); do \
		/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $(VERSION)" $$p && \
		/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $(RELEASE_BUILD_NUMBER)" $$p || exit 1; \
	done
	$(MAKE) dist VERSION=$(VERSION) BUILD_NUMBER=$(RELEASE_BUILD_NUMBER)
	git add $(RELEASE_PLISTS)
	git commit -m "Release v$(VERSION)"
	git tag -a v$(VERSION) -m "$(APP_NAME) $(VERSION)"
	git push origin HEAD
	git push origin v$(VERSION)
	gh release create v$(VERSION) \
		--title "$(APP_NAME) $(VERSION)" \
		$(NOTES_ARG) \
		"$(ZIP)#$(APP_NAME) $(VERSION) (macOS)"
	@echo "Released v$(VERSION)"
