# Pinecone Gallery — builds with Xcode Command Line Tools alone (no Xcode project).
#
#   make            build the app for this Mac           -> build/Pinecone Gallery.app
#   make run        build and launch
#   make install    build and copy to /Applications (or ~/Applications)
#   make test       run the layout unit tests
#   make e2e        run the end-to-end UI scenarios (see scripts/e2e)
#   make release    universal (Apple silicon + Intel) zip  -> dist/

APP_NAME    := Pinecone Gallery
BUNDLE      := build/$(APP_NAME).app
EXECUTABLE  := PineconeGallery
MIN_MACOS   := 13.0
VERSION     := $(shell /usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" Resources/Info.plist)
SOURCES     := $(wildcard Sources/*.swift)
SWIFTFLAGS  := -O -whole-module-optimization
ARCH        ?= $(shell uname -m)
ZIP         := dist/PineconeGallery-$(VERSION).zip

.PHONY: all app bundle-resources run install uninstall test e2e harness universal release clean icon

all: app

app: $(SOURCES) Resources/Info.plist Resources/AppIcon.icns
	@mkdir -p "$(BUNDLE)/Contents/MacOS" "$(BUNDLE)/Contents/Resources"
	swiftc $(SWIFTFLAGS) -target $(ARCH)-apple-macos$(MIN_MACOS) $(SOURCES) \
		-o "$(BUNDLE)/Contents/MacOS/$(EXECUTABLE)"
	@$(MAKE) --no-print-directory bundle-resources

bundle-resources:
	@cp Resources/Info.plist "$(BUNDLE)/Contents/Info.plist"
	@cp Resources/AppIcon.icns LICENSE "$(BUNDLE)/Contents/Resources/"
	@codesign --force --deep --sign - "$(BUNDLE)" 2>/dev/null
	@echo "Built $(BUNDLE)"

run: app
	@pkill -x $(EXECUTABLE) 2>/dev/null; sleep 0.3; open "$(BUNDLE)"

install: app
	@pkill -x $(EXECUTABLE) 2>/dev/null || true
	@if [ -w /Applications ]; then dest=/Applications; else dest="$$HOME/Applications"; mkdir -p "$$dest"; fi; \
		rm -rf "$$dest/$(APP_NAME).app"; cp -R "$(BUNDLE)" "$$dest/"; \
		echo "Installed to $$dest/$(APP_NAME).app"

uninstall:
	@rm -rf "/Applications/$(APP_NAME).app" "$$HOME/Applications/$(APP_NAME).app"
	@echo "Removed $(APP_NAME).app"

test:
	@mkdir -p build
	swiftc -O Sources/LayoutEngine.swift Tests/LayoutEngineTests.swift -o build/layout-tests
	./build/layout-tests

# App with the scripted test harness compiled in (never shipped).
harness: $(SOURCES)
	@mkdir -p "build/harness/$(APP_NAME).app/Contents/MacOS" "build/harness/$(APP_NAME).app/Contents/Resources"
	swiftc -Onone -D HARNESS -target $(ARCH)-apple-macos$(MIN_MACOS) $(SOURCES) Tests/Harness.swift \
		-o "build/harness/$(APP_NAME).app/Contents/MacOS/$(EXECUTABLE)"
	@cp Resources/Info.plist "build/harness/$(APP_NAME).app/Contents/Info.plist"
	@/usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier io.github.hemkum.pinecone-gallery.harness" \
		"build/harness/$(APP_NAME).app/Contents/Info.plist"
	@cp Resources/AppIcon.icns "build/harness/$(APP_NAME).app/Contents/Resources/"
	@codesign --force --sign - "build/harness/$(APP_NAME).app" 2>/dev/null

e2e: harness
	./scripts/e2e/run.sh

universal: $(SOURCES)
	@mkdir -p build/arm64 build/x86_64 "$(BUNDLE)/Contents/MacOS" "$(BUNDLE)/Contents/Resources"
	swiftc $(SWIFTFLAGS) -target arm64-apple-macos$(MIN_MACOS) $(SOURCES) -o build/arm64/$(EXECUTABLE)
	swiftc $(SWIFTFLAGS) -target x86_64-apple-macos$(MIN_MACOS) $(SOURCES) -o build/x86_64/$(EXECUTABLE)
	lipo -create build/arm64/$(EXECUTABLE) build/x86_64/$(EXECUTABLE) -output "$(BUNDLE)/Contents/MacOS/$(EXECUTABLE)"
	@$(MAKE) --no-print-directory bundle-resources

release: test universal
	@mkdir -p dist
	@rm -f "$(ZIP)"
	ditto -c -k --norsrc --noextattr --noqtn --noacl --keepParent "$(BUNDLE)" "$(ZIP)"
	@unzip -p "$(ZIP)" "$(APP_NAME).app/Contents/Resources/LICENSE" | cmp - LICENSE
	@! unzip -Z -1 "$(ZIP)" | grep -Eq '(^|/)(__MACOSX(/|$$)|\._)'
	@shasum -a 256 "$(ZIP)"

# Regenerates Resources/AppIcon.icns from scripts/make-icon.swift.
icon:
	@mkdir -p build/icon
	swiftc -O scripts/make-icon.swift -o build/icon/make-icon
	./build/icon/make-icon build/icon/AppIcon.iconset
	iconutil -c icns build/icon/AppIcon.iconset -o Resources/AppIcon.icns

clean:
	rm -rf build dist
