SHELL := /bin/bash

BUILD_DIR := build
SDK := $(shell xcrun --sdk macosx --show-sdk-path)
CXX := xcrun clang++
CC := xcrun clang
ARCHS ?= arm64 x86_64
BUILD_ARCHS := $(sort $(ARCHS))
ifeq ($(BUILD_ARCHS),)
$(error ARCHS must contain arm64 or x86_64)
endif
ifneq ($(filter-out arm64 x86_64,$(BUILD_ARCHS)),)
$(error Unsupported architecture in ARCHS)
endif
ARCH_FLAGS := $(foreach arch,$(BUILD_ARCHS),-arch $(arch))
ARCH_STAMP := $(BUILD_DIR)/.archs
COMMON_FLAGS := $(ARCH_FLAGS) -mmacosx-version-min=12.0 -isysroot "$(SDK)" -Wall -Wextra
OBJC_FLAGS := $(COMMON_FLAGS) -fobjc-arc -fblocks -std=gnu++20 -O2

PLUGIN_SOURCES := Sources/WCRefineMac.mm Sources/WCRPatchProfiles.mm \
	Sources/WCRRecallTip.mm Sources/WCRCodePatch.mm Sources/WCROriginalID.mm \
	Sources/WCRVoiceForward.mm Sources/WCRVoiceAutoText.mm Sources/WCRAvatarRound.mm \
	Sources/WCRMessageRepeat.mm Sources/WCRCommentRepeat.mm \
	Sources/WCRMessageBlock.mm Sources/WCRMessageBlockPicker.mm \
	Sources/WCRCodexReply.mm Sources/WCRConsole.mm Sources/WCRMessageCapture.mm Sources/WCRGroupLeaveMonitor.mm Sources/WCRAutoReceive.mm \
	Sources/WCRRedPacketGroupFilter.mm Sources/WCRTransferGroupFilter.mm \
	Sources/WCRFloatingID.mm Sources/WCRScreenCapture.mm \
	Sources/WCRAutoUpdate.mm \
	Sources/WCRContactName.mm \
	Sources/WCRConfigStore.mm Sources/WCRContactPicker.mm \
	Sources/WCRSessionSelect.mm Sources/WCRRecallNotify.mm \
	Sources/WCRMultiSelectLimit.mm Sources/WCRForwardLimit.mm Sources/WCRAutoMerge.mm Sources/WCRMessageFold.mm Sources/WCROtherApps.mm \
	Sources/WCRGroupName.mm Sources/WCRIDSearch.mm Sources/WCRMessageDecrypt.mm Sources/WCREmoticonSave.mm Sources/WCRImageToEmoticon.mm \
	Sources/WCRWindowObserverGuard.mm \
	Sources/WCRPrivateFriendStore.mm Sources/WCRPrivateFriendImporter.mm \
	Sources/WCRPrivateFriendHooks.mm Sources/WCRPrivateFriendUI.mm
PLUGIN_SOURCES += Sources/WCRX86Hook.mm
CLI_SOURCES := Tools/wcrefine-check.m Sources/WCRPatchProfiles.mm Sources/WCRCodePatch.mm
WECHAT_KEY_SCANNER := $(BUILD_DIR)/wechat-find-keys
APP_SOURCES := Sources/WCRefineForMacApp.mm Sources/WCRInstaller.mm \
	Sources/WCRLeftover.mm \
	Sources/WCRMachOInjector.mm Sources/WCRPatchProfiles.mm Sources/WCRCodePatch.mm
APP_BUNDLE := $(BUILD_DIR)/WCRefine-for-Mac.app
APP_BINARY := $(APP_BUNDLE)/Contents/MacOS/WCRefine-for-Mac
APP_ICON := Resources/WCRefine.icns
APP_SOCIAL_ICONS := Resources/GitHubTemplate.png Resources/TelegramTemplate.png
APP_SIGNATURE := $(BUILD_DIR)/.WCRefine-for-Mac.signed
VERSION := $(shell /usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist 2>/dev/null)
VERSION_FLAGS := -DWCR_PLUGIN_VERSION=\"$(VERSION)\"
DIST_NAME := WCRefine-For-Mac-$(VERSION)
DIST_ARCH := $(if $(filter arm64,$(BUILD_ARCHS)),arm64,x86_64)
DIST_APP := dist/$(DIST_NAME)-macos-$(DIST_ARCH).zip
DIST_SOURCE := dist/$(DIST_NAME)-source.tar.gz

SHARE_APP := $(BUILD_DIR)/WCRefineShare.app
SHARE_SIGNATURE := $(BUILD_DIR)/.WCRefineShare.signed
SHARE_TEMPLATE := $(BUILD_DIR)/share-template/WCRefineShare.appex
SHARE_BINARIES := Contents/MacOS/WCRefineShare Contents/Helpers/WCRefineShareHost \
	Contents/Helpers/WCRefineShare.appex/Contents/MacOS/WCRefineShare
BUNDLE_BINARIES := Contents/MacOS/WCRefine-for-Mac Contents/Resources/WCRefineMac.dylib \
	$(addprefix Contents/Resources/WCRefineShare.app/,$(SHARE_BINARIES))

.PHONY: all app clean check dist help share

all: $(BUILD_DIR)/WCRefineMac.dylib $(BUILD_DIR)/wcrefine-check $(WECHAT_KEY_SCANNER) app share

$(BUILD_DIR)/WCRefineMac.dylib: Sources/WCRAutoReceive.h Sources/WCRRedPacketGroupFilter.h Sources/WCRTransferGroupFilter.h

app: $(APP_SIGNATURE)

ifneq ($(shell cat "$(ARCH_STAMP)" 2>/dev/null),$(BUILD_ARCHS))
.PHONY: update-archs
$(ARCH_STAMP): update-archs
endif

$(ARCH_STAMP):
	@mkdir -p $(BUILD_DIR)
	@printf '%s\n' "$(BUILD_ARCHS)" > "$@.tmp" && mv "$@.tmp" "$@"

$(BUILD_DIR)/WCRefineMac.dylib $(BUILD_DIR)/wcrefine-check $(APP_BINARY) \
	$(BUILD_DIR)/WCRefineShareHost $(SHARE_TEMPLATE)/Contents/MacOS/WCRefineShare \
	$(SHARE_APP)/Contents/MacOS/WCRefineShare: $(ARCH_STAMP) Makefile

PET_JS := Resources/kimi-pet/pet.js
PET_STAGE := $(BUILD_DIR)/kimi-pet

$(PET_STAGE)/pet.js: $(PET_JS) Resources/kimi-pet/index.html
	@mkdir -p $(PET_STAGE)
	cp Resources/kimi-pet/index.html $(PET_STAGE)/index.html
	cp "$(PET_JS)" $(PET_STAGE)/pet.js

$(BUILD_DIR)/WCRefineMac.dylib: $(PLUGIN_SOURCES) Resources/Info.plist Sources/WCRPatchProfiles.h Sources/WCRLibcppString.h Sources/WCRX86Hook.h Sources/WCRRecallTip.h Sources/WCRCodePatch.h Sources/WCROriginalID.h Sources/WCRVoiceForward.h Sources/WCRVoiceAutoText.h Sources/WCRAvatarRound.h Sources/WCRMessageRepeat.h Sources/WCRMessageDecrypt.h Sources/WCREmoticonSave.h Sources/WCRImageToEmoticon.h Sources/WCRCommentRepeat.h Sources/WCRMessageBlock.h Sources/WCRCodexReply.h Sources/WCRConsole.h Sources/WCRMessageCapture.h Sources/WCRGroupLeaveMonitor.h Sources/WCRFloatingID.h Sources/WCRScreenCapture.h Sources/WCRAutoUpdate.h Sources/WCRContactName.h Sources/WCRConfigStore.h Sources/WCRContactPicker.h Sources/WCRSessionSelect.h Sources/WCRRecallNotify.h Sources/WCRMultiSelectLimit.h Sources/WCRForwardLimit.h Sources/WCRAutoMerge.h Sources/WCRMessageFold.h Sources/WCRGroupName.h Sources/WCROtherApps.h Sources/WCRIDSearch.h Sources/WCRWindowObserverGuard.h Sources/WCRPrivateFriendStore.h Sources/WCRPrivateFriendImporter.h Sources/WCRPrivateFriendHooks.h Sources/WCRPrivateFriendUI.h $(PET_STAGE)/pet.js
	@mkdir -p $(BUILD_DIR)
	$(CXX) $(OBJC_FLAGS) $(VERSION_FLAGS) -dynamiclib \
		-install_name @rpath/WCRefineMac.dylib \
		-framework Cocoa -framework Foundation -framework WebKit -framework AVFoundation -framework AVKit -framework UniformTypeIdentifiers -framework LocalAuthentication -framework Security -framework CoreGraphics -framework ImageIO -lz \
		-o $@ $(PLUGIN_SOURCES)
	codesign --force --sign - --timestamp=none $@

$(BUILD_DIR)/wcrefine-check: $(CLI_SOURCES) Sources/WCRPatchProfiles.h
	@mkdir -p $(BUILD_DIR)
	$(CXX) $(OBJC_FLAGS) -x objective-c++ -framework Foundation -o $@ $(CLI_SOURCES)

$(WECHAT_KEY_SCANNER): Tools/wechat_find_keys.c
	@mkdir -p $(BUILD_DIR)
	$(CC) $(COMMON_FLAGS) -O2 -o $@ $<

$(APP_BINARY): $(APP_SOURCES) Sources/WCRInstaller.h Sources/WCRLeftover.h \
		Sources/WCRMachOInjector.h \
		Sources/WCRPatchProfiles.h Sources/WCRCodePatch.h Resources/Info.plist
	@mkdir -p $(APP_BUNDLE)/Contents/MacOS $(APP_BUNDLE)/Contents/Resources
	$(CXX) $(OBJC_FLAGS) -framework Cocoa -framework Foundation \
		-o $@ $(APP_SOURCES)

$(APP_SIGNATURE): $(APP_BINARY) $(BUILD_DIR)/WCRefineMac.dylib $(PET_STAGE)/pet.js Resources/Info.plist $(APP_ICON) $(APP_SOCIAL_ICONS) $(SHARE_SIGNATURE)
	cp Resources/Info.plist $(APP_BUNDLE)/Contents/Info.plist
	cp $(BUILD_DIR)/WCRefineMac.dylib $(APP_BUNDLE)/Contents/Resources/WCRefineMac.dylib
	cp $(APP_ICON) $(APP_BUNDLE)/Contents/Resources/WCRefine.icns
	cp $(APP_SOCIAL_ICONS) $(APP_BUNDLE)/Contents/Resources/
	rm -rf $(APP_BUNDLE)/Contents/Resources/WCRefineShare.app
	ditto $(SHARE_APP) $(APP_BUNDLE)/Contents/Resources/WCRefineShare.app
	rm -rf $(APP_BUNDLE)/Contents/Resources/wcrefine-pet \
		$(APP_BUNDLE)/Contents/Resources/kimi-pet
	cp -R $(PET_STAGE) $(APP_BUNDLE)/Contents/Resources/kimi-pet
	codesign --force --sign - --timestamp=none \
		$(APP_BUNDLE)/Contents/Resources/WCRefineMac.dylib
	codesign --force --sign - --timestamp=none $(APP_BUNDLE)
	codesign --verify --deep --strict $(APP_BUNDLE)
	# Finder 按 .app 目录的修改时间缓存图标。只替换包内文件不会改这个时间。
	touch $(APP_BUNDLE)
	@touch $@

check: all
	$(BUILD_DIR)/wcrefine-check --app /Applications/WeChat.app

dist: all
	@mkdir -p dist
	COPYFILE_DISABLE=1 tar -czf "$(DIST_SOURCE)" \
		--exclude='./build' --exclude='./private' --exclude='./dist' --exclude='./.git' \
		--exclude='./.workbuddy-ai' --exclude='.DS_Store' --exclude='__pycache__' --exclude='*.pyc' .
	ditto -c -k --norsrc --noextattr --keepParent $(APP_BUNDLE) "$(DIST_APP)"
	@tmp=$$(mktemp -d "$(TMPDIR)/wcrefine-dist.XXXXXX") || exit 1; \
		trap 'rm -rf "$$tmp"' EXIT; \
		unzip -q "$(DIST_APP)" -d "$$tmp" && \
		cmp -s "$(APP_ICON)" "$$tmp/WCRefine-for-Mac.app/Contents/Resources/WCRefine.icns" && \
		test "$$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIconFile' "$$tmp/WCRefine-for-Mac.app/Contents/Info.plist")" = "WCRefine.icns" && \
		for binary in $(BUNDLE_BINARIES); do \
			path="$$tmp/WCRefine-for-Mac.app/$$binary"; \
			test -x "$$path" || exit 1; \
			for arch in $(BUILD_ARCHS); do \
				lipo "$$path" -verify_arch "$$arch" || exit 1; \
			done; \
		done && codesign --verify --deep --strict "$$tmp/WCRefine-for-Mac.app"
	cd dist && shasum -a 256 "$(notdir $(DIST_SOURCE))" "$(notdir $(DIST_APP))" \
		> "$(DIST_NAME)-sha256.txt"
	@printf 'source archive: %s\napp archive: %s\nchecksums: %s\n' \
		"$(CURDIR)/$(DIST_SOURCE)" "$(CURDIR)/$(DIST_APP)" \
		"$(CURDIR)/dist/$(DIST_NAME)-sha256.txt"

share: $(SHARE_SIGNATURE)

$(BUILD_DIR)/WCRefineShareHost: Share/WCRShareHostStub.m
	@mkdir -p $(BUILD_DIR)
	$(CC) $(COMMON_FLAGS) -O2 -o $@ Share/WCRShareHostStub.m

$(SHARE_TEMPLATE)/Contents/MacOS/WCRefineShare: Share/WCRShareViewController.mm
	@mkdir -p $(SHARE_TEMPLATE)/Contents/MacOS
	$(CXX) $(OBJC_FLAGS) -e _NSExtensionMain \
		-framework Foundation -framework AppKit \
		-o $@ Share/WCRShareViewController.mm
	codesign --force --sign - --timestamp=none $@

$(SHARE_APP)/Contents/MacOS/WCRefineShare: Share/WCRShareHost.mm Sources/WCROtherApps.mm Sources/WCROtherApps.h Resources/Info.plist
	@mkdir -p $(SHARE_APP)/Contents/MacOS
	$(CXX) $(OBJC_FLAGS) $(VERSION_FLAGS) -framework Cocoa -framework Foundation -framework ApplicationServices \
		-o $@ Share/WCRShareHost.mm Sources/WCROtherApps.mm

$(SHARE_SIGNATURE): $(SHARE_APP)/Contents/MacOS/WCRefineShare $(SHARE_TEMPLATE)/Contents/MacOS/WCRefineShare \
		$(BUILD_DIR)/WCRefineShareHost Share/Info.plist Share/Share.entitlements Resources/Info.plist
	mkdir -p $(SHARE_APP)/Contents/Resources $(SHARE_APP)/Contents/Helpers
	cp Share/Info.plist $(SHARE_APP)/Contents/Info.plist
	/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $(VERSION)" $(SHARE_APP)/Contents/Info.plist
	cp Share/Share.entitlements $(SHARE_APP)/Contents/Resources/Share.entitlements
	rm -rf $(SHARE_APP)/Contents/Helpers/WCRefineShare.appex
	mkdir -p $(SHARE_APP)/Contents/Helpers/WCRefineShare.appex/Contents/MacOS
	cp $(SHARE_TEMPLATE)/Contents/MacOS/WCRefineShare \
		$(SHARE_APP)/Contents/Helpers/WCRefineShare.appex/Contents/MacOS/WCRefineShare
	cp $(BUILD_DIR)/WCRefineShareHost $(SHARE_APP)/Contents/Helpers/WCRefineShareHost
	codesign --force --sign - --timestamp=none \
		$(SHARE_APP)/Contents/Helpers/WCRefineShare.appex/Contents/MacOS/WCRefineShare
	codesign --force --sign - --timestamp=none $(SHARE_APP)/Contents/Helpers/WCRefineShareHost
	codesign --force --sign - --timestamp=none $(SHARE_APP)
	codesign --verify --strict $(SHARE_APP)
	@touch $@

clean:
	rm -rf $(BUILD_DIR)

help:
	@printf '%s\n' \
		'  make all    构建 dylib、检查器、管理 App 与其他应用扩展' \
		'  make app    只构建管理 App' \
		'  make share  只构建其他应用扩展' \
		'  make $(WECHAT_KEY_SCANNER)  构建微信密钥扫描器' \
		'  make check  检查 /Applications/WeChat.app' \
		'  make dist   生成带 SHA-256 的源码归档' \
		'  make clean  删除 build 目录'
