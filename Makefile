APP        := build/OruCommand.app
BIN        := $(APP)/Contents/MacOS/OruCommand
SOURCES    := Package.swift $(shell find Sources Packages -name '*.swift' -not -path '*/.build/*' 2>/dev/null)
EMOJI_DATA := Packages/EmojiKit/Sources/EmojiKit/Resources/emoji.tsv
RESOURCES  := Resources/Info.plist Resources/AppIcon.icns $(EMOJI_DATA)

# Put `SIGN_ID := <identity or SHA-1>` in local.mk (gitignored) to sign with your own
# certificate; otherwise the app is ad-hoc signed. A stable identity matters here: with
# ad-hoc signing macOS forgets the Accessibility grant on every rebuild.
-include local.mk
SIGN_ID    ?= -
# `make release`: Developer ID identity and notarytool keychain profile (override in local.mk).
RELEASE_ID     ?= Developer ID Application: Nesin Technologies LLP (G6F5XSRP34)
NOTARY_PROFILE ?= orucommand
VERSION    := $(shell /usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Resources/Info.plist)
# The deployment target (macOS 13) is set in Package.swift. Each architecture gets its own
# build folder, then lipo joins them.
SPM         = swift build --scratch-path build/spm/$(1) $(SPMFLAGS)
SPM_RELEASE = $(call SPM,$(1)) -c release --triple $(1)-apple-macosx

.PHONY: all clean install run test testbuild budgets release icon

all: $(BIN)

$(BIN): $(SOURCES) $(RESOURCES)
	@mkdir -p $(APP)/Contents/MacOS $(APP)/Contents/Resources build/obj
	$(call SPM_RELEASE,arm64) --product OruCommand
	$(call SPM_RELEASE,x86_64) --product OruCommand
	lipo -create "$$($(call SPM_RELEASE,arm64) --show-bin-path)/OruCommand" \
	             "$$($(call SPM_RELEASE,x86_64) --show-bin-path)/OruCommand" -output $(BIN)
	strip -x $(BIN)
	cp Resources/Info.plist $(APP)/Contents/Info.plist
	cp Resources/AppIcon.icns $(EMOJI_DATA) $(APP)/Contents/Resources/
	codesign --force --sign "$(SIGN_ID)" $(APP)

# Unit tests for matching, ranking and shortcuts (no XCTest; runs with the Command Line Tools).
test:
	$(call SPM,test) --product OruCommandCoreTests
	"$$($(call SPM,test) --show-bin-path)/OruCommandCoreTests"

# A copy with the scripted input driver from Sources/OruCommand/DebugTools.swift compiled in, for
# end-to-end testing, plus build/obj/dbg to send it commands. Never ship this one.
TESTAPP := build/test/OruCommand.app
testbuild: $(SOURCES) $(RESOURCES)
	@mkdir -p $(TESTAPP)/Contents/MacOS $(TESTAPP)/Contents/Resources build/obj
	$(call SPM,debugtools) -c release -Xswiftc -DDEBUG_TOOLS --product OruCommand
	cp "$$($(call SPM,debugtools) -c release --show-bin-path)/OruCommand" $(TESTAPP)/Contents/MacOS/OruCommand
	cp Resources/Info.plist $(TESTAPP)/Contents/Info.plist
	cp Resources/AppIcon.icns $(EMOJI_DATA) $(TESTAPP)/Contents/Resources/
	codesign --force --sign "$(SIGN_ID)" $(TESTAPP)
	swiftc -O -module-cache-path build/cache scripts/dbg.swift -o build/obj/dbg

# Measures the PRD's performance budgets on the release build and fails if one is missed.
budgets: $(BIN)
	@mkdir -p build/obj
	swiftc -O -module-cache-path build/cache scripts/budgets.swift -o build/obj/budgets
	build/obj/budgets $(APP)

# Stops any running copy, installs to /Applications and starts the new build.
install: $(BIN)
	-pkill -x OruCommand
	rm -rf /Applications/OruCommand.app
	cp -R $(APP) /Applications/OruCommand.app
	open /Applications/OruCommand.app
	@echo "Installed to /Applications/OruCommand.app"

# Developer ID sign + notarize + staple a copy in build/release, then zip it for download.
release: $(BIN)
	@APP="$(APP)" RELEASE_ID="$(RELEASE_ID)" NOTARY_PROFILE="$(NOTARY_PROFILE)" VERSION="$(VERSION)" scripts/release.sh

# Redraws Resources/AppIcon.icns from scripts/make-icon.swift. Only needed when the icon changes.
icon:
	swift scripts/make-icon.swift build/AppIcon.iconset
	iconutil -c icns build/AppIcon.iconset -o Resources/AppIcon.icns

run: $(BIN)
	-pkill -x OruCommand
	open $(APP)

clean:
	rm -rf build
