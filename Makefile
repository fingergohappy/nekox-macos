PROJECT := Nekox.xcodeproj
SCHEME := Nekox
DESTINATION := platform=macOS,arch=arm64
SWIFTPM_CACHE_DIR ?= $(shell if [ -d /Volumes/finger-ssd ]; then echo /Volumes/finger-ssd/Developer/Caches/SwiftPM; else echo $(CURDIR)/.build/swiftpm; fi)

.PHONY: generate build test run clean

generate:
	xcodegen generate

build: generate
	mkdir -p "$(SWIFTPM_CACHE_DIR)"
	xcodebuild -project "$(PROJECT)" \
		-scheme "$(SCHEME)" \
		-destination "$(DESTINATION)" \
		-clonedSourcePackagesDirPath "$(SWIFTPM_CACHE_DIR)" \
		build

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
