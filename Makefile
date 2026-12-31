APP_NAME := DansTVRemote
APP_BUNDLE := $(APP_NAME).app
BUNDLE_ID := com.americandigitalservices.DansTVRemote
LEGACY_APP_NAME := AppleTVRemote
LEGACY_BUNDLE_ID := com.americandigitalservices.AppleTVRemote
VERSION ?= 1.16.0
TEAM_ID ?= 9ZXF22A8H2
NOTARY_PROFILE ?= notary-profile

.DEFAULT_GOAL := help
.PHONY: help build test unit-test ios ios-device ios-deploy dmg release publish release-publish clean

## Show available make commands
help:
	@echo "Dan's TV Remote ($(APP_NAME)) — Available make targets:"
	@echo ""
	@awk 'BEGIN { desc = "" } \
		/^## / { desc = substr($$0, 4); next } \
		/^[a-zA-Z0-9_-]+:/ { \
			target = substr($$1, 1, length($$1) - 1); \
			if (desc != "") { printf "  make %-16s %s\n", target, desc; desc = "" } \
		}' $(MAKEFILE_LIST)
	@echo ""
	@echo "Examples:"
	@echo "  make build"
	@echo "  make test"
	@echo "  make ios-deploy"
	@echo "  make ios-deploy DEVICE=\"My iPhone\""
	@echo "  make dmg VERSION=1.0.1"
	@echo "  make release VERSION=1.0.1"
	@echo "  make release publish VERSION=1.0.1"

## Build signed local DansTVRemote.app
build:
	TEAM_ID="$(TEAM_ID)" VERSION="$(VERSION)" ./build_app.sh

## Build and launch DansTVRemote.app, replacing any running instance
test: build
	@for proc in "$(APP_NAME)" "$(LEGACY_APP_NAME)"; do \
		if pgrep -x "$$proc" >/dev/null 2>&1; then \
			echo "Stopping running $$proc..."; \
			osascript -e 'tell application id "$(BUNDLE_ID)" to quit' >/dev/null 2>&1 || true; \
			osascript -e 'tell application id "$(LEGACY_BUNDLE_ID)" to quit' >/dev/null 2>&1 || true; \
			pkill -x "$$proc" 2>/dev/null || true; \
			for i in 1 2 3 4 5 6 7 8 9 10; do \
				pgrep -x "$$proc" >/dev/null 2>&1 || break; \
				sleep 0.2; \
			done; \
			pkill -9 -x "$$proc" 2>/dev/null || true; \
		fi; \
	done
	@echo "Launching $(APP_BUNDLE)..."
	@open -n "./$(APP_BUNDLE)"

## Run XCTest unit test suite
unit-test:
	xcodebuild -project DansTVRemote.xcodeproj -scheme DansTVRemote -derivedDataPath DerivedData -allowProvisioningUpdates test

## Build iOS app for iPhone Simulator
ios:
	xcodegen generate
	xcodebuild -project DansTVRemote.xcodeproj -scheme DansTVRemoteiOS -destination 'generic/platform=iOS Simulator' -derivedDataPath DerivedData build

## Build signed iOS app for physical iPhone/iPad
ios-device:
	xcodegen generate
	xcodebuild -project DansTVRemote.xcodeproj -scheme DansTVRemoteiOS -destination 'generic/platform=iOS' -derivedDataPath DerivedData -allowProvisioningUpdates build

## Build and install iOS app onto local network / USB developer devices (optional: DEVICE=name)
ios-deploy:
	TEAM_ID="$(TEAM_ID)" DEVICE="$(DEVICE)" ./deploy_ios.sh

## Build signed drag-to-Applications DMG (auto-uses Developer ID if installed)
dmg:
	TEAM_ID="$(TEAM_ID)" ./build_dmg.sh "$(VERSION)"

## Build Developer ID signed, Apple-notarized, and stapled live-deploy DMG
release:
	TEAM_ID="$(TEAM_ID)" RELEASE=1 NOTARIZE=1 NOTARY_PROFILE="$(NOTARY_PROFILE)" ./build_dmg.sh "$(VERSION)"

## Upload stapled release DMG + SHA-256 to a GitHub Release (use: make release publish VERSION=1.0.1)
publish:
	TEAM_ID="$(TEAM_ID)" NOTARY_PROFILE="$(NOTARY_PROFILE)" ./publish_release.sh "$(VERSION)"

## Alias for 'make release publish'
release-publish: release publish

## Remove gitignored build artifacts and reset working tree to HEAD
clean:
	git clean -ffXd && git reset --hard HEAD
