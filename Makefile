SHELL := /bin/bash
export PATH := $(HOME)/.cargo/bin:/opt/homebrew/bin:/opt/homebrew/opt/rustup/bin:/usr/local/bin:/usr/local/opt/rustup/bin:$(PATH)
export MACOSX_DEPLOYMENT_TARGET := 14.0
CC := xcrun clang
FLAGS := -O2 -fobjc-arc -fblocks -Wall -Wextra -Wno-unused-parameter -Wno-sign-compare -ISources -IBridge -Ibuild/whisper/whisper.cpp-1.9.2/include -Ibuild/whisper/whisper.cpp-1.9.2/ggml/include
LINK := -framework WebKit -framework NaturalLanguage -framework CoreSpotlight -framework PDFKit -lz -lsqlite3 -framework Contacts -framework Security -framework Cocoa -framework LocalAuthentication -framework UserNotifications -framework AVKit -framework AVFoundation -framework QuartzCore -framework ImageIO -framework CoreMedia -framework CoreImage -framework CoreGraphics -framework UniformTypeIdentifiers -framework AudioToolbox -framework Quartz -framework QuickLookThumbnailing
# The hardened client only loads system libraries, even without an Apple Team ID.
ENGINE_LIB := build/zapfast-main/target/release/libzapfast.a
ENGINE_LINK := $(ENGINE_LIB) -Wl,-dead_strip -Wl,-exported_symbol,_mw_* -Wl,-u,_mw_animated_read -Wl,-u,_mw_animated_free -Wl,-u,_mw_copy_line -Wl,-u,_mw_decode_voice -Wl,-u,_mw_decode_voice_bytes -Wl,-u,_mw_free_voice -framework SystemConfiguration -framework OpenGL -framework ApplicationServices -framework CoreVideo -framework Carbon -framework CoreLocation -framework Metal -framework CoreText -framework ServiceManagement -framework CoreAudio -framework ColorSync -framework CoreServices -lc++ -liconv
SRC := $(wildcard Sources/*.m)
SWIFT_FLAGS := -swift-version 5 -import-objc-header Sources/MWVoiceBridge.h -parse-as-library -O -target $(shell uname -m)-apple-macos$(MACOSX_DEPLOYMENT_TARGET) -module-cache-path build/SwiftCache
SWIFT_LIBS := -L$(dir $(shell xcrun --find swiftc))../lib/swift/macosx -L/usr/lib/swift -framework Speech
WHISPER_LINK := build/whisper/libMWWhisper.a -framework Accelerate -framework Metal -framework MetalKit
SPEECH_LINK := build/MWAppleSpeech.o $(SWIFT_LIBS) $(WHISPER_LINK)
APPLE_MEDIA := Sources/MWAppleAttachment.m Sources/MWAppleLocation.m Sources/MWAppleDownloads.m
.PHONY: configure-signing check-signing signing-test app preview demo test bridge-test check-live verify-live verify-preview benchmark stage engine fetch
app: engine
	bash Bridge/bundle.sh live
preview: engine
	bash Bridge/bundle.sh preview
.PHONY: portable-test-app
portable-test-app: engine
	bash Bridge/bundle.sh portable-test
configure-signing:
	bash Bridge/signing.sh configure
check-signing:
	bash Bridge/signing.sh check
signing-test:
	bash Tests/SigningTests.sh
	bash Tests/StableReaderTests.sh
demo:
	bash Bridge/bundle.sh demo
stage:
	bash Bridge/prepare.sh
fetch: stage whisper-model
	bash Bridge/cargo.sh fetch --locked
engine: stage
	bash Bridge/cargo.sh rustc --target-dir target --locked --release --lib --crate-type=staticlib -- --print=native-static-libs
bridge-test:
	python3 Tests/check_bridge.py
	$(CC) $(FLAGS) Sources/MWLocalization.m -DMW_DEMO=0 Sources/MWEngine.m Sources/MWStore.m Tests/BridgeABI.m -Lbuild/adapter-tests/target/debug -lcheck_mw -Wl,-rpath,@executable_path/adapter-tests/target/debug $(LINK) -o build/bridge-tests
	./build/bridge-tests
	$(CC) $(FLAGS) -DMW_DEMO=0 -DMW_BRIDGE_TEST=1 $(SRC) $(SPEECH_LINK) -lc++ -Lbuild/adapter-tests/target/debug -lcheck_mw $(LINK) -framework ServiceManagement -o build/link-check
	@echo "AppKit linked against the isolated Rust test library"
check-live: stage
	bash Bridge/cargo.sh test --locked --lib -- mac_archive::tests mac_history::tests mac_phone::tests mac_bridge::tests mac_copy::tests mac_desktop::tests animation::mac_animated::tests app_lock::tests sticker_pace::tests
	$(MAKE) app
	$(MAKE) verify-live
LIVE_DIR := $(if $(filter 1,$(MW_STAGE_UPDATE)),build/Update-0.1.3-40,build)
verify-preview: LIVE_DIR := build/Preview-0.1.3-40
verify-live verify-preview:
	bash Bridge/signing.sh $(if $(filter verify-preview,$@),verify-preview,verify) $(LIVE_DIR)/macWhatsApp.app
	$(MAKE) test-runtime LIVE_DIR="$(LIVE_DIR)"
	@if [[ "$@" == verify-preview && -f .signing-identity ]]; then \
	    echo "This ad hoc preview bypasses the signed archive reader. For a live relaunch, open SignPreview.command in Finder."; \
	    echo "After verification, launch $(subst /Preview-,/Signed-,$(LIVE_DIR))/macWhatsApp.app."; \
	fi
.PHONY: test-runtime
test-runtime: speech-bridge-test whisper-test
	$(CC) $(FLAGS) Sources/MWLocalization.m Sources/MWFormatting.m Sources/MWCopy.m Sources/MWTranscript.m Sources/MWReelPlayer.m Sources/MWThumbnails.m $(APPLE_MEDIA) Sources/MWAnimated.m Sources/MWViews.m Sources/MWStore.m Tests/LiveABI.m $(ENGINE_LINK) $(LINK) -o $(LIVE_DIR)/live-abi
	./$(LIVE_DIR)/live-abi
	$(CC) $(FLAGS) Sources/MWLocalization.m -DMW_TEST_LIVE_ANIMATED=1 Tests/AnimatedTests.m $(ENGINE_LINK) $(LINK) -o $(LIVE_DIR)/animated-tests
	./$(LIVE_DIR)/animated-tests
benchmark:
	cd Benchmarks && ./run.sh
test: demo transcript-test reel-test voice-test phone-test signing-test messages-test reader-test session-test year-test search-test
	$(CC) $(FLAGS) -DMW_DEMO=0 -fsyntax-only $(SRC)
	$(CC) $(FLAGS) Sources/MWLocalization.m Sources/MWStore.m Sources/MWEngine.m Tests/StoreTests.m -DMW_DEMO=1 $(LINK) -o build/store-tests
	./build/store-tests
	$(CC) $(FLAGS) Sources/MWLocalization.m -DMW_DEMO=1 Sources/MWStore.m Sources/MWDemo.m Tests/DemoTests.m $(LINK) -o build/demo-tests
	./build/demo-tests
	$(CC) $(FLAGS) Sources/MWLocalization.m -DMW_DEMO=1 Sources/MWActions.m Sources/MWViews.m Sources/MWFormatting.m Sources/MWStore.m Tests/MenuTests.m $(LINK) -o build/menu-tests
	./build/menu-tests
	$(CC) $(FLAGS) Sources/MWLocalization.m Sources/MWActivity.m Tests/ActivityTests.m $(LINK) -o build/activity-tests
	./build/activity-tests
	$(CC) $(FLAGS) Sources/MWLocalization.m Sources/MWFormatting.m Sources/MWCopy.m Tests/CopyTests.m $(LINK) -o build/copy-tests
	./build/copy-tests
	$(CC) $(FLAGS) Sources/MWLocalization.m -DMW_DEMO=1 Sources/MWViews.m Sources/MWFormatting.m Sources/MWStore.m Tests/ComposerTests.m $(LINK) -o build/composer-tests
	./build/composer-tests
	$(CC) $(FLAGS) Sources/MWLocalization.m -DMW_DEMO=1 Sources/MWViews.m Sources/MWFormatting.m Sources/MWStore.m Tests/AvatarTests.m $(LINK) -o build/avatar-tests
	./build/avatar-tests
	$(CC) $(FLAGS) Sources/MWLocalization.m Sources/MWThumbnails.m $(APPLE_MEDIA) Tests/ThumbnailTests.m $(LINK) -o build/thumbnail-tests
	./build/thumbnail-tests
	$(CC) $(FLAGS) Sources/MWLocalization.m -DMW_DEMO=1 Tests/VisibleMediaTests.m $(LINK) -o build/visible-media-tests
	./build/visible-media-tests
	$(CC) $(FLAGS) Sources/MWLocalization.m Tests/AnimatedTests.m $(LINK) -o build/animated-tests
	./build/animated-tests
	$(CC) $(FLAGS) Sources/MWLocalization.m Sources/MWMediaEditor.m Tests/MediaEditorTests.m $(LINK) -o build/media-editor-tests
	./build/media-editor-tests
	$(CC) $(FLAGS) Sources/MWLocalization.m Tests/LocalizationTests.m $(LINK) -o build/localization-tests
	./build/localization-tests build/macWhatsApp-Demo.app/Contents/Resources
	cp build/macWhatsApp-Demo.app/Contents/MacOS/macWhatsApp build/window-tests
	./build/window-tests --ui-test
	mkdir -p build/language-window
	python3 Bridge/localizations.py build/language-window
	$(CC) $(FLAGS) -O0 -DMW_DEMO=1 $(SRC) $(SPEECH_LINK) -lc++ Tests/LanguageWindowTests.m $(LINK) -framework ServiceManagement -o build/language-window/language-tests
	./build/language-window/language-tests --ui-test
export FLAGS LINK ENGINE_LINK SPEECH_LINK

.PHONY: phone-test
phone-test:
	@mkdir -p build
	$(CC) $(FLAGS) -IHelpers Helpers/MWBackupSink.m Tests/PhoneStreamTests.m -framework Foundation -o build/phone-stream-tests
	./build/phone-stream-tests
	bash Bridge/usb.sh --test
	@set -e; for suite in USB Chats Backup Import; do \
	    extra=""; if [ "$$suite" = Import ]; then extra="Sources/MWPhoneChats.m Sources/MWPhoneBackup.m"; fi; \
	    $(CC) $(FLAGS) Sources/MWPhone$$suite.m $$extra Tests/Phone$${suite}Tests.m -framework Foundation -lsqlite3 -o build/phone-$$suite-tests; \
	    ./build/phone-$$suite-tests; \
	done
	$(CC) $(FLAGS) -DMW_DEMO=1 $(SRC) $(SPEECH_LINK) -lc++ Tests/PhoneWindowTests.m $(LINK) -framework ServiceManagement -o build/phone-window-tests
	./build/phone-window-tests --ui-test

.PHONY: messages-test reader-test
messages-test:
	@mkdir -p build
	$(CC) $(FLAGS) Sources/MWAppleContacts.m Tests/AppleContactsTests.m -framework Foundation -framework Contacts -o build/apple-contacts-tests
	./build/apple-contacts-tests
	$(CC) $(FLAGS) Sources/MWEmailSuggestions.m Tests/EmailSuggestionsTests.m -framework Foundation -o build/email-suggestions-tests
	./build/email-suggestions-tests
	$(CC) $(FLAGS) Sources/MWLocalization.m Sources/MWAddressPicker.m Tests/AddressPickerTests.m -framework AppKit -framework Foundation -o build/address-picker-tests
	./build/address-picker-tests
	$(CC) $(FLAGS) -DMW_DEMO=1 Sources/MWLocalization.m Sources/MWStore.m Sources/MWEngine.m Sources/MWViews.m Sources/MWFormatting.m Sources/MWShared.m Sources/MWSharedExport.m Sources/MWAppleReader.m Sources/MWTranscript.m Sources/MWReelPlayer.m Sources/MWCopy.m Sources/MWAnimated.m Sources/MWThumbnails.m $(APPLE_MEDIA) Tests/SharedPagingTests.m $(LINK) -o build/shared-paging-tests
	./build/shared-paging-tests
	$(CC) $(FLAGS) Sources/MWSharedExport.m Sources/MWAppleAttachment.m Tests/SharedExportTests.m $(LINK) -o build/shared-export-tests
	./build/shared-export-tests
	$(CC) $(FLAGS) Sources/MWAppleReader.m $(APPLE_MEDIA) Sources/MWTimeline.m Tests/AppleReaderTests.m $(LINK) -o build/apple-reader-tests
	./build/apple-reader-tests
	$(CC) $(FLAGS) Sources/MWAppleAttachment.m Tests/AppleAttachmentTests.m $(LINK) -o build/apple-attachment-tests
	./build/apple-attachment-tests
	$(CC) $(FLAGS) Sources/MWAppleReader.m Sources/MWAppleLocation.m Sources/MWAppleDownloads.m Tests/AppleSyndicationTests.m $(LINK) -o build/apple-syndication-tests
	./build/apple-syndication-tests
	$(CC) $(FLAGS) Tests/AppleDownloadTests.m -framework Cocoa -o build/apple-download-tests
	./build/apple-download-tests
	$(CC) $(FLAGS) $(APPLE_MEDIA) Tests/AppleLocationTests.m $(LINK) -o build/apple-location-tests
	./build/apple-location-tests
	$(CC) $(FLAGS) Sources/MWLocalization.m Sources/MWTranscript.m Sources/MWReelPlayer.m Sources/MWThumbnails.m $(APPLE_MEDIA) Sources/MWAnimated.m Sources/MWFormatting.m Sources/MWCopy.m Tests/AppleMediaViewTests.m $(LINK) -o build/apple-media-view-tests
	./build/apple-media-view-tests
	$(CC) $(FLAGS) Sources/MWLocalization.m Sources/MWTranscript.m Sources/MWReelPlayer.m Sources/MWThumbnails.m $(APPLE_MEDIA) Sources/MWAnimated.m Sources/MWFormatting.m Sources/MWCopy.m Sources/MWTimeline.m Tests/TimelineTests.m $(LINK) -o build/timeline-tests
	./build/timeline-tests
reader-test:
	@mkdir -p build
	$(CC) $(FLAGS) -DMW_ARCHIVE_TEST=1 Helpers/MWArchiveReader.m Sources/MWArchiveClient.m Tests/ArchiveReaderTests.m -framework Foundation -framework Security -o build/archive-reader-tests
	./build/archive-reader-tests

.PHONY: session-test
session-test:
	@mkdir -p build
	$(CC) $(FLAGS) Sources/MWLocalization.m Sources/MWStore.m Sources/MWAppleContacts.m Sources/MWAppleReader.m $(APPLE_MEDIA) Sources/MWAddressPicker.m Sources/MWLinkedChats.m Sources/MWEmailSuggestions.m Sources/MWMessagesHistory.m Sources/MWTimeline.m Tests/MessagesHistoryTests.m $(LINK) -o build/messages-session-tests
	./build/messages-session-tests

.PHONY: year-test
year-test:
	@mkdir -p build
	$(CC) $(FLAGS) -DMW_DEMO=1 Sources/MWLocalization.m Sources/MWStore.m Sources/MWEngine.m Sources/MWTimeline.m Sources/MWYearHistory.m Sources/MWHistoryNavigation.m Sources/MWLinkedChats.m Sources/MWAppleContacts.m Sources/MWAddressPicker.m Sources/MWTranscript.m Sources/MWReelPlayer.m Sources/MWThumbnails.m $(APPLE_MEDIA) Sources/MWAnimated.m Sources/MWFormatting.m Sources/MWCopy.m Tests/YearHistoryTests.m $(LINK) -o build/year-tests
	./build/year-tests

.PHONY: search-test
search-test:
	mkdir -p build
	$(CC) $(FLAGS) Sources/MWAppleAttachment.m Sources/MWDocumentSearch.m Tests/DocumentSearchTests.m $(LINK) -o build/document-search-tests
	./build/document-search-tests
	$(CC) $(FLAGS) Sources/MWConversationSearch.m Sources/MWTimeline.m Sources/MWDocumentSearch.m Sources/MWAppleAttachment.m Tests/ConversationSearchTests.m $(LINK) -o build/conversation-search-tests
	./build/conversation-search-tests
	$(CC) $(FLAGS) Sources/MWSpotlight.m Sources/MWTimeline.m Tests/SpotlightTests.m $(LINK) -o build/spotlight-tests
	./build/spotlight-tests
	$(CC) $(FLAGS) Sources/MWLocalization.m Sources/MWStore.m Sources/MWAppleContacts.m Sources/MWAppleReader.m $(APPLE_MEDIA) Sources/MWAddressPicker.m Sources/MWLinkedChats.m Sources/MWEmailSuggestions.m Sources/MWMessagesHistory.m Sources/MWTimeline.m -DMW_DEMO=1 Sources/MWEngine.m Sources/MWSpotlight.m Sources/MWSpotlightController.m Sources/MWSpotlightSources.m Tests/SpotlightSourcesTests.m $(LINK) -o build/spotlight-sources-tests
	./build/spotlight-sources-tests
	$(CC) $(FLAGS) Sources/MWSidebarLinks.m Tests/SidebarLinksTests.m $(LINK) -o build/sidebar-links-tests
	./build/sidebar-links-tests

.PHONY: voice-test
voice-test:
	@mkdir -p build
	$(CC) $(FLAGS) Tests/VoiceAPITests.m -framework Foundation -o build/voice-api-tests
	./build/voice-api-tests
	$(CC) $(FLAGS) Sources/MWLocalization.m Tests/VoiceSessionTests.m -framework Foundation -framework NaturalLanguage -o build/voice-session-tests
	./build/voice-session-tests
	$(CC) $(FLAGS) Tests/VoiceSettingsTests.m $(LINK) -o build/voice-settings-tests
	./build/voice-settings-tests

app preview portable-test-app demo bridge-test phone-test: build/MWAppleSpeech.o
build/whisper/libMWWhisper.a: Bridge/whisper.sh
	bash Bridge/whisper.sh library

.PHONY: whisper-model
whisper-model:
	bash Bridge/whisper.sh model

app preview portable-test-app demo: whisper-model
build/MWAppleSpeech.o: Sources/MWAppleSpeech.swift Sources/MWVoiceBridge.h Sources/MWWhisper.h Sources/MWVoiceText.h build/whisper/libMWWhisper.a Makefile
	@mkdir -p build
	xcrun swiftc $(SWIFT_FLAGS) -c $< -o $@


.PHONY: speech-bridge-test
speech-bridge-test: build/MWAppleSpeech.o
	xcrun swiftc $(SWIFT_FLAGS) -whole-module-optimization -c Sources/MWAppleSpeech.swift Tests/VoiceInputTests.swift -o build/speech-fixtures.o
	$(CC) $(FLAGS) Tests/AppleSpeechTests.m Sources/MWWhisper.m build/speech-fixtures.o $(SWIFT_LIBS) $(WHISPER_LINK) $(ENGINE_LINK) $(LINK) -o build/apple-speech-tests
	./build/apple-speech-tests

.PHONY: whisper-test
whisper-test: build/whisper/libMWWhisper.a whisper-model
	$(CC) $(FLAGS) Tests/WhisperTests.m Sources/MWWhisper.m $(WHISPER_LINK) -lc++ -framework Foundation -o build/whisper-tests
	python3 -c 'import array, wave; wav=wave.open("build/whisper/whisper.cpp-1.9.2/samples/jfk.wav"); assert (wav.getnchannels(),wav.getsampwidth(),wav.getframerate())==(1,2,16000); pcm=array.array("h",wav.readframes(wav.getnframes())); array.array("f",(n/32768 for n in pcm)).tofile(open("build/whisper/jfk.f32","wb"))'
	./build/whisper-tests build/whisper/ggml-small.bin build/whisper/jfk.f32


.PHONY: reel-test
reel-test:
	@mkdir -p build
	$(CC) $(FLAGS) Sources/MWLocalization.m Sources/MWReelPlayer.m Tests/ReelPlayerTests.m -framework Cocoa -framework WebKit -o build/reel-player-tests
	./build/reel-player-tests

.PHONY: transcript-test
transcript-test:
	@mkdir -p build
	$(CC) $(FLAGS) Sources/MWLocalization.m Sources/MWTranscript.m Sources/MWReelPlayer.m Sources/MWThumbnails.m $(APPLE_MEDIA) Sources/MWAnimated.m Sources/MWFormatting.m Sources/MWCopy.m Tests/TranscriptTests.m $(LINK) -o build/transcript-tests
	./build/transcript-tests
