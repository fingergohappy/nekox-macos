PROJECT := Nekox.xcodeproj
SCHEME := Nekox
DESTINATION := platform=macOS,arch=arm64
SWIFTPM_CACHE_DIR ?= $(shell if [ -d /Volumes/finger-ssd ]; then echo /Volumes/finger-ssd/Developer/Caches/SwiftPM; else echo $(CURDIR)/.build/swiftpm; fi)

.PHONY: icon generate build release install test run clean

icon:
	swift scripts/generate_icon.swift

generate:
	xcodegen generate

build: generate
	mkdir -p "$(SWIFTPM_CACHE_DIR)"
	xcodebuild -project "$(PROJECT)" \
		-scheme "$(SCHEME)" \
		-destination "$(DESTINATION)" \
		-clonedSourcePackagesDirPath "$(SWIFTPM_CACHE_DIR)" \
		build

release: generate
	mkdir -p "$(SWIFTPM_CACHE_DIR)"
	xcodebuild -project "$(PROJECT)" \
		-scheme "$(SCHEME)" \
		-configuration Release \
		-destination "$(DESTINATION)" \
		-clonedSourcePackagesDirPath "$(SWIFTPM_CACHE_DIR)" \
		build

install: release
	@APP_PATH=$$(xcodebuild -project "$(PROJECT)" \
		-scheme "$(SCHEME)" \
		-configuration Release \
		-destination "$(DESTINATION)" \
		-clonedSourcePackagesDirPath "$(SWIFTPM_CACHE_DIR)" \
		-showBuildSettings | awk -F ' = ' '/ TARGET_BUILD_DIR = / {dir=$$2} / FULL_PRODUCT_NAME = / {name=$$2} END {print dir "/" name}'); \
	echo "Installing $$APP_PATH -> /Applications/Nekox.app"; \
	rm -rf /Applications/Nekox.app; \
	cp -R "$$APP_PATH" /Applications/Nekox.app; \
	mkdir -p "$$HOME/.local/bin"; \
	printf '#!/bin/sh\nopen -a /Applications/Nekox.app "$$@"\n' > "$$HOME/.local/bin/nekox-app"; \
	chmod +x "$$HOME/.local/bin/nekox-app"; \
	LSREG="/System/Library/Frameworks/CoreServices.framework/Versions/Current/Frameworks/LaunchServices.framework/Versions/Current/Support/lsregister"; \
	DEBUG_APP="$$(dirname "$$APP_PATH")/../Debug/Nekox.app"; \
	[ -d "$$DEBUG_APP" ] && "$$LSREG" -u "$$DEBUG_APP" >/dev/null 2>&1 || true; \
	"$$LSREG" -f /Applications/Nekox.app >/dev/null 2>&1 || true; \
	echo "Installed /Applications/Nekox.app and $$HOME/.local/bin/nekox-app"

test: generate
	mkdir -p "$(SWIFTPM_CACHE_DIR)"
	xcodebuild -project "$(PROJECT)" \
		-scheme "$(SCHEME)" \
		-destination "$(DESTINATION)" \
		-clonedSourcePackagesDirPath "$(SWIFTPM_CACHE_DIR)" \
		test

run: build
	@APP_PATH=$$(xcodebuild -project "$(PROJECT)" \
		-scheme "$(SCHEME)" \
		-destination "$(DESTINATION)" \
		-clonedSourcePackagesDirPath "$(SWIFTPM_CACHE_DIR)" \
		-showBuildSettings | awk -F ' = ' '/ TARGET_BUILD_DIR = / {dir=$$2} / FULL_PRODUCT_NAME = / {name=$$2} END {print dir "/" name}'); \
	echo "Opening $$APP_PATH"; \
	open "$$APP_PATH"

clean:
	xcodebuild -project "$(PROJECT)" \
		-scheme "$(SCHEME)" \
		-destination "$(DESTINATION)" \
		-clonedSourcePackagesDirPath "$(SWIFTPM_CACHE_DIR)" \
		clean || true
	rm -rf "$(PROJECT)" build/
