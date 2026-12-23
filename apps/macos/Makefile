# Copera SSH for macOS. Requires Xcode, xcodegen and swiftlint (Homebrew).
PROJECT      := Termio.xcodeproj
SCHEME       := Termio
DERIVED_DATA := build/DerivedData
KIT          := Packages/TermioKit
BRAND        := ../../brand/brand.json

# Display name and bundle id come from brand/brand.json (single source; plutil reads JSON).
APP_NAME  := $(shell /usr/bin/plutil -extract name raw -o - $(BRAND) 2>/dev/null)
BUNDLE_ID := $(shell /usr/bin/plutil -extract bundleId raw -o - $(BRAND) 2>/dev/null)
APP_REPO  := $(shell /usr/bin/plutil -extract repo raw -o - $(BRAND) 2>/dev/null)
APP       := $(DERIVED_DATA)/Build/Products/Debug/$(APP_NAME).app

# Development team for signing: $TEAM_ID, else the gitignored .team-id file. Never echoed.
TEAM_ID ?= $(strip $(shell cat .team-id 2>/dev/null))

# Sparkle EdDSA public key (SUPublicEDKey) from the gitignored .sparkle-public-key; without it the
# build keeps project.yml's placeholder and the updater stays off.
SPARKLE_PUBLIC_KEY ?= $(strip $(shell cat .sparkle-public-key 2>/dev/null))

# API origin override for a local API (e.g. TERMIO_API_BASE_URL=http://127.0.0.1:3000), from the
# environment or the make command line; unset keeps project.yml's per-configuration origin.
TERMIO_API_BASE_URL ?=

# APP_NAME may contain spaces ("Copera SSH"): always quote it (and APP) in recipes.

.PHONY: gen build run test lint release publish sparkle-key dmg-background clean

gen:
	@test -n "$(APP_NAME)" -a -n "$(BUNDLE_ID)" -a -n "$(APP_REPO)" || { echo "error: could not read name/bundleId/repo from $(BRAND)"; exit 1; }
	APP_NAME="$(APP_NAME)" BUNDLE_ID="$(BUNDLE_ID)" APP_REPO="$(APP_REPO)" xcodegen generate --spec project.yml

# Signed Debug build (Apple Development identity, manual style, no provisioning profile),
# Apple Silicon only. The xcodebuild line is not echoed because it carries the team id.
# -skipPackagePluginValidation: SwiftTerm ships a build-tool plugin (SwiftTermBuildInfoPlugin,
# generates version/terminfo sources) that xcodebuild otherwise refuses until trusted in Xcode.
build: gen
	@test -n "$(TEAM_ID)" || { echo "error: set TEAM_ID or create .team-id with your Apple development team id"; exit 1; }
	@echo "xcodebuild -scheme $(SCHEME) -configuration Debug (signed)"
	@set -o pipefail; xcodebuild -project $(PROJECT) -scheme $(SCHEME) -configuration Debug \
		-destination 'platform=macOS,arch=arm64' -derivedDataPath $(DERIVED_DATA) -skipPackagePluginValidation \
		CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="Apple Development" PROVISIONING_PROFILE_SPECIFIER= \
		DEVELOPMENT_TEAM="$(TEAM_ID)" $(if $(SPARKLE_PUBLIC_KEY),SPARKLE_PUBLIC_KEY="$(SPARKLE_PUBLIC_KEY)") \
		$(if $(TERMIO_API_BASE_URL),TERMIO_API_BASE_URL="$(TERMIO_API_BASE_URL)") build 2>&1 | sed -E -e "s/$(TEAM_ID)/<team>/g" -e 's/(Apple Development|Developer ID Application): [^"]*/\1: <identity>/g'

run: build
	-@pkill -x "$(APP_NAME)" 2>/dev/null; true
	open "$(APP)"

# Package tests, then the app-side logic tests (Termio/Logic + TermioTests).
test:
	cd "$(KIT)" && swift test
	@echo "xcodebuild test -scheme TermioLogicTests (app-side logic, hostless)"
	@mkdir -p build; status=0; xcodebuild -project $(PROJECT) -scheme TermioLogicTests -destination 'platform=macOS,arch=arm64' \
		-derivedDataPath $(DERIVED_DATA) -skipPackagePluginValidation CODE_SIGNING_ALLOWED=NO test > build/logic-tests.log 2>&1 || status=$$?; \
		sed "s/$(TEAM_ID)/<team>/g" build/logic-tests.log | grep -E "^[^ ]* *(Test|Suite)|error:|\*\* TEST" | tail -40; exit $$status

lint:
	swiftlint lint --strict

# Developer ID signed, notarized and stapled DMG + zip + checksums.txt + Sparkle-signed appcast.xml
# in build/release/dist (nothing is uploaded). DRY_RUN=1 runs the local steps and stops before the
# first network call. Team id, certificate names and keys never reach the output.
# Usage: make release VERSION=x.y.z [BUILD=n] [DRY_RUN=1]
release:
	@test -n "$(VERSION)" || { echo "usage: make release VERSION=x.y.z [BUILD=n] [DRY_RUN=1]"; exit 1; }
	@echo "scripts/release.sh $(VERSION)$(if $(BUILD), --build $(BUILD))$(if $(filter 1,$(DRY_RUN)), (DRY_RUN))"
	@TEAM_ID="$(TEAM_ID)" DRY_RUN="$(DRY_RUN)" scripts/release.sh "$(VERSION)" $(if $(BUILD),--build "$(BUILD)")

# Tag v<x.y.z>, push the tag and create the GitHub release from build/release/dist (run
# `make release` first). DRY_RUN=1 checks locally and prints the plan without touching the network.
# Usage: make publish VERSION=x.y.z [YES=1] [DRY_RUN=1]
publish:
	@test -n "$(VERSION)" || { echo "usage: make publish VERSION=x.y.z [YES=1] [DRY_RUN=1]"; exit 1; }
	@echo "scripts/publish.sh (VERSION=$(VERSION) YES=$(YES) DRY_RUN=$(DRY_RUN))"
	@VERSION="$(VERSION)" YES="$(YES)" DRY_RUN="$(DRY_RUN)" scripts/publish.sh

# Owner only, once: creates the Sparkle EdDSA key in the login keychain (account "termio", a
# protocol constant), writes the public key to .sparkle-public-key and exports the private key
# backup to ~/Desktop/termio-sparkle.key. The private key is never printed.
sparkle-key:
	@scripts/sparkle-key.sh

# Redraws Branding/dmg-background.png (+ @2x) with CoreGraphics; the caption uses the brand name.
dmg-background:
	swift Branding/render-dmg-background.swift "$(APP_NAME)" Branding

clean:
	rm -rf build $(PROJECT) $(KIT)/.build
