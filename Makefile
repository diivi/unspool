# Build Unspool.app without an Xcode project.
#   make            build build.noindex/Unspool.app (release, size-optimized, signed)
#   make run        build and launch
#   make install    install to /Applications (where Raycast, Spotlight and Launchpad look)
#   make test       unit tests for the core library
#   make release    Developer ID signed, notarized build.noindex/Unspool-<version>.dmg (VERSION=1.1)
#   make ios          build the iPhone app (ios/, needs XcodeGen: brew install xcodegen)
#   make ios-install  build it and install it on the iPhone (unlocked, paired). IPHONE=<udid> for another device
# Rename the app:   make APP_NAME=Journal BUNDLE_ID=com.example.journal
# Signing: the first "Apple Development" certificate in your keychain (Xcode → Settings → Accounts makes
# one, a free Apple ID is enough). Without one the app is signed ad hoc and the desktop widgets are left out.

APP_NAME  ?= Unspool
VERSION   ?= 1.1
BUILD_NUM := $(shell date +%s)
BUNDLE_ID ?= in.divyansh.unspool
SCHEME    ?= unspool
# ".noindex": Spotlight (and so Raycast) skips build products, so only the installed app shows up.
BUILD_DIR := build.noindex
APP       := $(BUILD_DIR)/$(APP_NAME).app
INSTALL_DIR ?= /Applications
LSREGISTER := /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
BIN       := .build/release/Unspool
# A stable signature keeps macOS privacy permissions (Documents access) across rebuilds.
SIGN_ID   ?= $(shell security find-identity -v -p codesigning 2>/dev/null | awk '/Apple Development/ {print $$2; exit}')
# The certificate's team (its OU), which names the app group the app and its widgets share.
TEAM_ID   ?= $(shell n=$$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development/ {print $$2; exit}'); \
	[ -n "$$n" ] && security find-certificate -c "$$n" -p 2>/dev/null | openssl x509 -noout -subject 2>/dev/null | sed -n 's/.*OU *= *\([A-Z0-9]*\).*/\1/p')
APP_GROUP := $(if $(TEAM_ID),$(TEAM_ID).unspool,)
# Extra codesign flags; `make release` adds the hardened runtime and a secure timestamp (notarization needs both).
SIGN_FLAGS ?=
# Where Sparkle looks for new versions: the appcast.xml attached to the latest GitHub release.
# Empty for everyday builds (only `make release` sets it), so a local build never offers an update.
GITHUB_REPO ?= diivi/unspool
FEED_URL  ?=
SPARKLE   := .build/artifacts/sparkle/Sparkle
# Under the hardened runtime each of these must be declared, or macOS refuses the request silently.
APP_ENTITLEMENTS := <key>com.apple.security.automation.apple-events</key><true/><key>com.apple.security.personal-information.photos-library</key><true/><key>com.apple.security.personal-information.calendars</key><true/><key>com.apple.security.personal-information.location</key><true/><key>com.apple.security.device.audio-input</key><true/>
# Entitlements: the app group, when there is a team to name it.
define entitlements
printf '<?xml version="1.0" encoding="UTF-8"?>\n<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n<plist version="1.0"><dict>%s%s</dict></plist>\n' \
	'$(1)' '$(if $(APP_GROUP),<key>com.apple.security.application-groups</key><array><string>$(APP_GROUP)</string></array>,)' > $(2)
endef

.PHONY: all app run install test clean icon harness ios ios-install widgets release

all: app

SWIFT_FLAGS ?=

app:
	swift build -c release --product Unspool -Xswiftc -Osize $(SWIFT_FLAGS)
	rm -rf "$(APP)"
	mkdir -p "$(APP)/Contents/MacOS" "$(APP)/Contents/Resources"
	cp "$(BIN)" "$(APP)/Contents/MacOS/$(APP_NAME)"
	$(if $(findstring UNSPOOL_HARNESS,$(SWIFT_FLAGS)),true,strip -x "$(APP)/Contents/MacOS/$(APP_NAME)")
	sed -e 's/__APP_NAME__/$(APP_NAME)/g' -e 's/__BUNDLE_ID__/$(BUNDLE_ID)/g' -e 's/__SCHEME__/$(SCHEME)/g' -e 's/__APP_GROUP__/$(APP_GROUP)/g' \
		-e 's/__VERSION__/$(VERSION)/g' -e 's/__BUILD__/$(BUILD_NUM)/g' -e 's|__FEED_URL__|$(FEED_URL)|g' \
		Resources/Info.plist > "$(APP)/Contents/Info.plist"
	@if [ -f Resources/AppIcon.icns ]; then cp Resources/AppIcon.icns "$(APP)/Contents/Resources/"; fi
	cp Resources/common-words.txt Resources/common-words-LICENSE.txt "$(APP)/Contents/Resources/"
	@# The welcome and tour clips (Scripts/onboarding-clips/clips.py records them).
	@if [ -d Resources/Onboarding ]; then cp -R Resources/Onboarding "$(APP)/Contents/Resources/"; fi
	@# What's Playing reads other apps through /usr/bin/perl, which loads this (NowPlaying/now-playing.m).
	mkdir -p "$(APP)/Contents/Frameworks"
	xcrun clang -dynamiclib -fobjc-arc -Os -arch arm64 -mmacosx-version-min=15.0 -framework Foundation \
		NowPlaying/now-playing.m -o "$(APP)/Contents/Frameworks/libUnspoolNowPlaying.dylib"
	codesign --force $(SIGN_FLAGS) --sign "$(if $(SIGN_ID),$(SIGN_ID),-)" "$(APP)/Contents/Frameworks/libUnspoolNowPlaying.dylib"
	@# Sparkle (updates): the framework beside the app, its helpers signed inside out.
	cp -R $(SPARKLE)/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework "$(APP)/Contents/Frameworks/"
	install_name_tool -add_rpath @executable_path/../Frameworks "$(APP)/Contents/MacOS/$(APP_NAME)" 2>/dev/null || true
	@F="$(APP)/Contents/Frameworks/Sparkle.framework/Versions/B"; S="$(if $(SIGN_ID),$(SIGN_ID),-)"; \
	for x in "$$F"/XPCServices/*.xpc "$$F/Autoupdate" "$$F/Updater.app"; do codesign --force $(SIGN_FLAGS) --sign "$$S" "$$x"; done; \
	codesign --force $(SIGN_FLAGS) --sign "$$S" "$(APP)/Contents/Frameworks/Sparkle.framework"
	$(if $(or $(findstring UNSPOOL_HARNESS,$(SWIFT_FLAGS)),$(if $(APP_GROUP),,x)),,$(MAKE) widgets)
	$(call entitlements,$(APP_ENTITLEMENTS),$(BUILD_DIR)/Unspool.entitlements)
	codesign --force $(SIGN_FLAGS) --sign "$(if $(SIGN_ID),$(SIGN_ID),-)" --entitlements $(BUILD_DIR)/Unspool.entitlements "$(APP)"
	@echo "Built $(APP)"

run: app
	-@pkill -x "$(APP_NAME)"; sleep 0.3
	open "$(APP)"

# Updates the installed app in place: the bundle never disappears, so launchers keep it listed.
# (rsync writes each file anew and renames it over the old one, which the code signature needs.)
install: app
	-@pkill -x "$(APP_NAME)"; pkill -x Drift; sleep 0.3
	mkdir -p "$(INSTALL_DIR)/$(APP_NAME).app"
	rsync -a --delete "$(APP)/" "$(INSTALL_DIR)/$(APP_NAME).app/"
	@# A copy from before the move to /Applications would show up twice.
	@if [ "$(INSTALL_DIR)" != "$(HOME)/Applications" ] && [ -d "$(HOME)/Applications/$(APP_NAME).app" ]; then \
		$(LSREGISTER) -u "$(HOME)/Applications/$(APP_NAME).app"; rm -rf "$(HOME)/Applications/$(APP_NAME).app"; fi
	@# Unspool was called Drift (in.divyansh.drift) before release: remove that copy so it isn't listed twice.
	@if [ "$(APP_NAME)" = Unspool ] && [ -d "$(INSTALL_DIR)/Drift.app" ] && \
		[ "$$(defaults read "$(INSTALL_DIR)/Drift.app/Contents/Info" CFBundleIdentifier 2>/dev/null)" = in.divyansh.drift ]; then \
		$(LSREGISTER) -u "$(INSTALL_DIR)/Drift.app"; rm -rf "$(INSTALL_DIR)/Drift.app"; fi
	$(LSREGISTER) -f "$(INSTALL_DIR)/$(APP_NAME).app"
	@echo "Installed to $(INSTALL_DIR)/$(APP_NAME).app"

# Desktop widgets (SwiftUI, a separate process macOS runs; the app itself stays AppKit-only).
APPEX := $(APP)/Contents/PlugIns/UnspoolWidgets.appex
widgets:
	cd MacWidgets && xcodegen -q
	sed -e 's/__APP_NAME__/$(APP_NAME)/g' -e 's/__BUNDLE_ID__/$(BUNDLE_ID)/g' -e 's/__BUILD__/$(BUILD_NUM)/g' -e 's/__VERSION__/$(VERSION)/g' \
		-e 's/__APP_GROUP__/$(APP_GROUP)/g' -e "s/__SDK_VERSION__/$$(xcrun --sdk macosx --show-sdk-version)/g" -e "s/__SDK_BUILD__/$$(xcrun --sdk macosx --show-sdk-build-version)/g" \
		MacWidgets/Info.plist > $(BUILD_DIR)/widgets-Info.plist
	set -o pipefail; xcodebuild -project MacWidgets/UnspoolMacWidgets.xcodeproj -scheme UnspoolWidgets -configuration Release \
		-derivedDataPath $(BUILD_DIR)/widgets INFOPLIST_FILE="$(CURDIR)/$(BUILD_DIR)/widgets-Info.plist" \
		PRODUCT_BUNDLE_IDENTIFIER=$(BUNDLE_ID).widgets build | grep -E "(error|warning): |BUILD" || true
	test -d $(BUILD_DIR)/widgets/Build/Products/Release/UnspoolWidgets.appex
	rm -rf "$(APPEX)"
	mkdir -p "$(APP)/Contents/PlugIns"
	cp -R $(BUILD_DIR)/widgets/Build/Products/Release/UnspoolWidgets.appex "$(APPEX)"
	$(call entitlements,<key>com.apple.security.app-sandbox</key><true/>,$(BUILD_DIR)/UnspoolWidgets.entitlements)
	codesign --force $(SIGN_FLAGS) --sign "$(if $(SIGN_ID),$(SIGN_ID),-)" --entitlements $(BUILD_DIR)/UnspoolWidgets.entitlements "$(APPEX)"

# A build to give away: signed with your Developer ID certificate, notarized by Apple, in a DMG.
# Once: create the certificate (Xcode → Settings → Accounts → Manage Certificates → + → Developer ID
# Application), then save notary credentials:
#   xcrun notarytool store-credentials unspool --apple-id <you> --team-id <team>
# NOTARIZE=0 skips Apple's check (for trying the build).
DEVID_NAME := $(shell security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Developer ID Application/ {print $$2; exit}')
NOTARY_PROFILE ?= unspool
NOTARIZE ?= 1
DMG := $(BUILD_DIR)/$(APP_NAME)-$(VERSION).dmg
release:
	@test -n "$(DEVID_NAME)" || (echo "No Developer ID Application certificate in the keychain (Xcode → Settings → Accounts → Manage Certificates)." && exit 1)
	$(MAKE) app SIGN_ID="$(DEVID_NAME)" SIGN_FLAGS="--options runtime --timestamp" \
		FEED_URL="https://github.com/$(GITHUB_REPO)/releases/latest/download/appcast.xml" \
		TEAM_ID=$$(security find-certificate -c "$(DEVID_NAME)" -p | openssl x509 -noout -subject | sed -n 's/.*OU *= *\([A-Z0-9]*\).*/\1/p')
	codesign --verify --deep --strict "$(APP)"
	rm -rf $(BUILD_DIR)/dmg "$(DMG)"
	mkdir -p $(BUILD_DIR)/dmg
	cp -R "$(APP)" $(BUILD_DIR)/dmg/
	ln -s /Applications $(BUILD_DIR)/dmg/Applications
	hdiutil create -quiet -volname "$(APP_NAME)" -srcfolder $(BUILD_DIR)/dmg -format UDZO -ov "$(DMG)"
	codesign --force --timestamp --sign "$(DEVID_NAME)" "$(DMG)"
	@if [ "$(NOTARIZE)" = 1 ]; then \
		xcrun notarytool submit "$(DMG)" --keychain-profile $(NOTARY_PROFILE) --wait && xcrun stapler staple "$(DMG)" && \
		spctl --assess --type open --context context:primary-signature -v "$(DMG)"; \
	fi
	@# The update feed: signs the DMG with the key in the login keychain (generate_keys made it).
	rm -rf $(BUILD_DIR)/appcast && mkdir -p $(BUILD_DIR)/appcast && cp "$(DMG)" $(BUILD_DIR)/appcast/
	$(SPARKLE)/bin/generate_appcast --download-url-prefix "https://github.com/$(GITHUB_REPO)/releases/download/v$(VERSION)/" $(BUILD_DIR)/appcast
	@echo "Built $(DMG) and $(BUILD_DIR)/appcast/appcast.xml (attach both to the v$(VERSION) release)"

# Test build with the scripted driver in Sources/Unspool/TestHarness.swift. Not for daily use.
harness:
	$(MAKE) app SWIFT_FLAGS="-Xswiftc -DUNSPOOL_HARNESS"

icon:
	swift Scripts/make-icon.swift Resources/AppIcon.icns

test:
	swift test

IPHONE ?= $(shell xcrun devicectl list devices 2>/dev/null | awk '/iPhone/ && /available/ && /physical/ {for (i=1;i<=NF;i++) if ($$i ~ /^[0-9A-F]{8}-[0-9A-F]{16}$$/) {print $$i; exit}}')
IOS_APP := $(BUILD_DIR)/ios/Build/Products/Release-iphoneos/Unspool.app

ios:
	cd ios && xcodegen -q
	set -o pipefail; xcodebuild -project ios/Unspool.xcodeproj -scheme Unspool -configuration Release -destination 'generic/platform=iOS' \
		-allowProvisioningUpdates -derivedDataPath $(BUILD_DIR)/ios build | grep -E "(error|warning): |BUILD"

ios-install: ios
	@test -n "$(IPHONE)" || (echo "No unlocked, paired iPhone found. Unlock it, or pass IPHONE=<udid>." && exit 1)
	xcrun devicectl device install app --device $(IPHONE) $(IOS_APP)

clean:
	rm -rf .build "$(BUILD_DIR)"
