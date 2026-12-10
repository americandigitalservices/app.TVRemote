APP_NAME := DansTVRemote
APP_BUNDLE := $(APP_NAME).app
BUNDLE_ID := com.americandigitalservices.DansTVRemote
LEGACY_APP_NAME := AppleTVRemote
LEGACY_BUNDLE_ID := com.americandigitalservices.AppleTVRemote
VERSION ?= 1.0.0

.DEFAULT_GOAL := build
.PHONY: build test unit-test dmg clean

## Build signed local DansTVRemote.app
build:
	./build_app.sh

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

## Build signed drag-to-Applications DMG (override version via: make dmg VERSION=1.0.1)
dmg:
	./build_dmg.sh "$(VERSION)"

## Remove gitignored build artifacts and reset staged changes
clean:
	git clean -fXd
	git reset HEAD
