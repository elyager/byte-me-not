APP_DISPLAY := Byte Me Not
EXECUTABLE  := ByteMeNot
AUTO_SIGNING_IDENTITY := $(shell security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p; s/.*"\(Apple Development: [^"]*\)".*/\1/p' | head -n 1)
SIGNING_IDENTITY ?= $(if $(AUTO_SIGNING_IDENTITY),$(AUTO_SIGNING_IDENTITY),-)
RELEASE_SIGNING_IDENTITY ?= $(shell security find-identity -v -p codesigning 2>/dev/null | sed -n 's/.*"\(Developer ID Application: [^"]*\)".*/\1/p' | head -n 1)
BUILDDIR := .build/release
XCODE_PRODUCTS := .build/xcode/Build/Products/Release
SPARKLE_FRAMEWORK := .build/xcode-packages/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework
BUNDLE := $(BUILDDIR)/$(APP_DISPLAY).app
LOCAL_SIGNING = CODE_SIGN_IDENTITY=- CODE_SIGNING_REQUIRED=NO
RELEASE_SETTINGS = ENABLE_CODE_COVERAGE=NO CLANG_COVERAGE_MAPPING=NO DEAD_CODE_STRIPPING=YES

.PHONY: build bundle run stop clean install dmg notarize release release-beta check-release-signing

build:
	xcodebuild -skipPackagePluginValidation -skipMacroValidation -scheme $(EXECUTABLE) -configuration Release -destination 'platform=macOS' -derivedDataPath .build/xcode -clonedSourcePackagesDirPath .build/xcode-packages $(RELEASE_SETTINGS) $(LOCAL_SIGNING) build
	mkdir -p $(BUILDDIR)
	cp $(XCODE_PRODUCTS)/$(EXECUTABLE) $(BUILDDIR)/$(EXECUTABLE)
	cp -R $(XCODE_PRODUCTS)/*.bundle $(BUILDDIR)/ 2>/dev/null || true

bundle: build
	rm -rf "$(BUNDLE)"
	mkdir -p "$(BUNDLE)/Contents/MacOS" "$(BUNDLE)/Contents/Resources" "$(BUNDLE)/Contents/Frameworks"
	cp "$(BUILDDIR)/$(EXECUTABLE)" "$(BUNDLE)/Contents/MacOS/$(EXECUTABLE)"
	cp Resources/Info.plist "$(BUNDLE)/Contents/Info.plist"
	cp -R "$(BUILDDIR)"/*.bundle "$(BUNDLE)/Contents/Resources/" 2>/dev/null || true
	ditto "$(SPARKLE_FRAMEWORK)" "$(BUNDLE)/Contents/Frameworks/Sparkle.framework"
	install_name_tool -add_rpath @executable_path/../Frameworks "$(BUNDLE)/Contents/MacOS/$(EXECUTABLE)" 2>/dev/null || true
	codesign --force --timestamp=none --entitlements Resources/ByteMeNot.entitlements --sign "$(SIGNING_IDENTITY)" "$(BUNDLE)"

check-release-signing:
	@case "$(RELEASE_SIGNING_IDENTITY)" in \
		"Developer ID Application: "?*) ;; \
		*) echo 'Set RELEASE_SIGNING_IDENTITY="Developer ID Application: Your Name (TEAM_ID)" to build a release DMG.' >&2; exit 1 ;; \
	esac

dmg: check-release-signing
	$(MAKE) bundle
	sh Scripts/make-dmg.sh "$(BUNDLE)" "$(RELEASE_SIGNING_IDENTITY)"

notarize: check-release-signing
	$(MAKE) dmg RELEASE_SIGNING_IDENTITY="$(RELEASE_SIGNING_IDENTITY)"
	sh Scripts/release.sh --no-publish

release: check-release-signing
	$(MAKE) dmg RELEASE_SIGNING_IDENTITY="$(RELEASE_SIGNING_IDENTITY)"
	sh Scripts/release.sh

release-beta: check-release-signing
	$(MAKE) dmg RELEASE_SIGNING_IDENTITY="$(RELEASE_SIGNING_IDENTITY)"
	sh Scripts/release.sh --beta

run: bundle stop
	open "$(BUNDLE)"

install: bundle stop
	rm -rf "/Applications/$(APP_DISPLAY).app"
	cp -R "$(BUNDLE)" "/Applications/$(APP_DISPLAY).app"
	open "/Applications/$(APP_DISPLAY).app"

stop:
	-pkill -x $(EXECUTABLE) 2>/dev/null; true

clean:
	rm -rf .build output
