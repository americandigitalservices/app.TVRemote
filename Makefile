APP_NAME := AppleTVRemote
APP_BUNDLE := $(APP_NAME).app
BUNDLE_ID := com.americandigitalservices.AppleTVRemote
VERSION ?= 1.0.0

.DEFAULT_GOAL := build
.PHONY: build test dmg clean

## Build signed local AppleTVRemote.app
build:
	./build_app.sh

## Build and launch AppleTVRemote.app, replacing any running instance
test: build
	@if pgrep -x "$(APP_NAME)" >/dev/null 2>&1; then \
		echo "Stopping running $(APP_NAME)..."; \
		osascript -e 'tell application id "$(BUNDLE_ID)" to quit' >/dev/null 2>&1 || true; \
		pkill -x "$(APP_NAME)" 2>/dev/null || true; \
		for i in 1 2 3 4 5 6 7 8 9 10; do \
			pgrep -x "$(APP_NAME)" >/dev/null 2>&1 || break; \
			sleep 0.2; \
		done; \
		pkill -9 -x "$(APP_NAME)" 2>/dev/null || true; \
	fi
	@echo "Launching $(APP_BUNDLE)..."
	@open -n "./$(APP_BUNDLE)"

## Build signed drag-to-Applications DMG (override version via: make dmg VERSION=1.0.1)
dmg:
	./build_dmg.sh "$(VERSION)"

## Remove built app bundle, DMG outputs, and DerivedData
clean:
	rm -rf "$(APP_BUNDLE)" dist DerivedData
