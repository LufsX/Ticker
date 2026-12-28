APP        := Ticker.app
INSTALL_DIR ?= /Applications
BIN        := .build/release/Ticker
PLIST      := Resources/Info.plist
I18N_TSV   := Resources/i18n.tsv
CARGO      ?= cargo
RUSTC      ?= rustc
HARDWARE   := Sources/TickerHardware
SCRIPTS    := Scripts
RUST_OUT   := .build/hardware
SCRIPT_OUT := .build/scripts
RUST_LIB   := $(RUST_OUT)/release/libticker_hardware.a
SCRIPT_BIN := $(SCRIPT_OUT)/release/ticker-scripts
# Swift Build adds Xcode-only search paths on CLT and omits full LTO at link time.
# Use the Swift driver on these toolchains. Keep SwiftPM for older toolchains and explicit overrides.
SWIFT_BUILD_FLAGS ?=
USE_SWIFTC = $(if $(strip $(SWIFT_BUILD_FLAGS)),,$(shell swift build --help | grep -q 'default: swiftbuild' && echo yes))
RUSTFLAGS_HW := -C force-unwind-tables=no -C symbol-mangling-version=v0
export TMPDIR := $(CURDIR)/.build/tmp
export CLANG_MODULE_CACHE_PATH := $(CURDIR)/.build/ModuleCache
export SWIFTPM_MODULECACHE_OVERRIDE := $(CLANG_MODULE_CACHE_PATH)

.PHONY: all hardware scripts hardware-check build bundle run install stop bench clean probe version release release-local release-sign release-notarize appcast

all: bundle

hardware:
	@mkdir -p "$(TMPDIR)"
	@MACOSX_DEPLOYMENT_TARGET=14.0 RUSTFLAGS="$(RUSTFLAGS_HW)" $(CARGO) build --release --offline --locked \
		--manifest-path "$(HARDWARE)/Cargo.toml" --target-dir "$(RUST_OUT)"

scripts:
	@mkdir -p "$(TMPDIR)"
	@MACOSX_DEPLOYMENT_TARGET=14.0 $(CARGO) build --release --offline --locked \
		--manifest-path "$(SCRIPTS)/Cargo.toml" --target-dir "$(SCRIPT_OUT)"

build: hardware scripts
ifeq ($(USE_SWIFTC),yes)
	@set -e; out=.build/swiftc/release; mkdir -p "$$out"; \
		find Sources/Ticker -name '*.swift' -print | LC_ALL=C sort | sed 's/.*/"&"/' > "$$out/sources"; \
		swift -D TICKER_RELEASE_FLAGS Package.swift > "$$out/flags"; \
		{ swiftc --version 2>&1; xcrun --show-sdk-path; xcrun --show-sdk-build-version; cat "$$out/flags"; \
		  cksum Makefile "$(RUST_LIB)"; xargs cksum < "$$out/sources"; } > "$$out/inputs"; \
		if [ ! -x "$$out/Ticker" ] || ! cmp -s "$$out/inputs" "$$out/last-build"; then \
			rm -f "$$out/last-build"; \
			swiftc -emit-executable -emit-module-path "$$out/Ticker.swiftmodule" \
				-target arm64-apple-macos14.0 -module-name Ticker -swift-version 5 \
				-enable-experimental-feature Extern -D SWIFT_PACKAGE -g -lto=llvm-full \
				@"$$out/flags" @"$$out/sources" "$(RUST_LIB)" -framework IOKit -framework CoreFoundation \
				-Xlinker -object_path_lto -Xlinker "$(TMPDIR)/Ticker-lto.o" -o "$$out/Ticker"; \
			mv "$$out/inputs" "$$out/last-build"; \
		fi; \
		ln -sfn swiftc/release .build/release
else
	@# Retain the LTO object until SwiftPM has generated the release dSYM.
	@# SwiftPM tracks changes to linker arguments, so include the archive digest in the symlink name.
	@digest=$$("$(SCRIPT_BIN)" sha256 "$(RUST_LIB)") && \
		archive="$(CURDIR)/$(RUST_OUT)/libticker_hardware-$$digest.a" && \
		ln -sfn "release/libticker_hardware.a" "$$archive" && \
		swift build $(SWIFT_BUILD_FLAGS) -c release --experimental-lto-mode full -Xlinker "$$archive" \
			-Xlinker -object_path_lto -Xlinker "$(TMPDIR)/Ticker-lto.o" \
			--cache-path .build/cache --config-path .build/config --security-path .build/security --manifest-cache local
endif
	@printf 'built %s\n' "$(BIN)"

hardware-check: hardware scripts
	@mkdir -p "$(RUST_OUT)/checks"
	@$(CARGO) test --offline --locked --manifest-path "$(HARDWARE)/Cargo.toml" --target-dir "$(RUST_OUT)"
	@$(CARGO) test --offline --locked --manifest-path "$(SCRIPTS)/Cargo.toml" --target-dir "$(SCRIPT_OUT)"
	@if [ -d "private/probes" ]; then \
		for name in ports report thermal killer; do \
			$(RUSTC) --edition 2024 -O -D warnings "private/probes/$$name-smoke.rs" \
				-L "$(RUST_OUT)/release" -lticker_hardware -lframework=IOKit -lframework=CoreFoundation \
				-C link-arg=-Wl,-dead_strip -o "$(RUST_OUT)/checks/$$name" && "$(RUST_OUT)/checks/$$name" || exit; \
		done; \
	fi

bundle: build
	@rm -rf $(APP)
	@mkdir -p $(APP)/Contents/MacOS $(APP)/Contents/Resources "$(TMPDIR)"
	@base_ver=$${APP_VERSION:-$$(/usr/bin/plutil -extract CFBundleShortVersionString raw -o - "$(PLIST)")}; \
		git_rev=$${APP_REVISION:-$$(git rev-list --count HEAD 2>/dev/null || echo 0)}; \
		git_hash=$${APP_HASH:-$$(git rev-parse --short HEAD 2>/dev/null || echo unknown)}; \
		full_ver="$${base_ver}-r$${git_rev}-$${git_hash}"; \
		cp "$(PLIST)" "$(TMPDIR)/Info.plist"; \
		/usr/bin/plutil -replace CFBundleShortVersionString -string "$$base_ver" "$(TMPDIR)/Info.plist"; \
		/usr/bin/plutil -replace CFBundleVersion -string "$$git_rev" "$(TMPDIR)/Info.plist"; \
		/usr/bin/plutil -replace TickerCommitHash -string "$$git_hash" "$(TMPDIR)/Info.plist"; \
		/usr/bin/plutil -replace TickerFullVersion -string "$$full_ver" "$(TMPDIR)/Info.plist"; \
		/usr/bin/plutil -convert binary1 -o "$(APP)/Contents/Info.plist" "$(TMPDIR)/Info.plist"
	@LC_ALL=C sort -r -o "$(TMPDIR)/i18n.tsv" "$(I18N_TSV)"
	@/usr/bin/compression_tool -encode -a lzma -i "$(TMPDIR)/i18n.tsv" -o "$(APP)/Contents/Resources/i18n.xz"
	@cp $(BIN) $(APP)/Contents/MacOS/Ticker
	@# dyld binds imports from chained fixups. Keep debug symbols in the release dSYM.
	@strip -N $(APP)/Contents/MacOS/Ticker
	@codesign --force --sign - --pagesize "$$(getconf PAGESIZE)" $(APP)
	@ver=$$(/usr/bin/plutil -extract TickerFullVersion raw -o - "$(APP)/Contents/Info.plist" 2>/dev/null || echo dev); \
		printf 'bundled %s %s (%s)\n' "$(APP)" "$$ver" "$$(du -sh $(APP) | cut -f1)"

run: bundle
	@pkill -x Ticker || test $$? -eq 1
	@sleep 0.3
	@cd / && env -u TMPDIR -u CLANG_MODULE_CACHE_PATH -u SWIFTPM_MODULECACHE_OVERRIDE open "$(CURDIR)/$(APP)"
	@printf 'launched %s\n' "$(APP)"

install: bundle
	@pkill -x Ticker || test $$? -eq 1
	@sleep 0.3
	@mkdir -p "$(INSTALL_DIR)"
	@rm -rf "$(INSTALL_DIR)/$(APP)"
	@ditto "$(APP)" "$(INSTALL_DIR)/$(APP)"
	@cd / && env -u TMPDIR -u CLANG_MODULE_CACHE_PATH -u SWIFTPM_MODULECACHE_OVERRIDE open "$(INSTALL_DIR)/$(APP)"
	@printf 'installed %s/%s\n' "$(INSTALL_DIR)" "$(APP)"

stop:
	@pkill -x Ticker || test $$? -eq 1
	@echo stopped

bench: bundle scripts
	@"$(SCRIPT_BIN)" bench $(BENCH_SECONDS)

clean:
	@rm -rf .build $(APP)

probe: build
	@$(BIN) --sample 5 1000

version: scripts
	@"$(SCRIPT_BIN)" version

release: scripts
	@set -- release; \
	if [ -n "$(TO)" ]; then set -- "$$@" "$(TO)"; fi; \
	if [ "$(DRY_RUN)" = "1" ]; then set -- "$$@" --dry-run; fi; \
	if [ "$(NO_CHANGELOG)" = "1" ]; then set -- "$$@" --no-changelog; fi; \
	if [ "$(COMMIT)" = "1" ]; then set -- "$$@" --commit; fi; \
	if [ "$(TAG)" = "1" ]; then set -- "$$@" --tag; fi; \
	if [ "$(PUSH)" = "1" ]; then set -- "$$@" --push; fi; \
	if [ "$(ALLOW_DOWNGRADE)" = "1" ]; then set -- "$$@" --allow-downgrade; fi; \
	"$(SCRIPT_BIN)" version "$$@"

release-local: scripts
	@"$(SCRIPT_BIN)" release local

release-sign: scripts
	@"$(SCRIPT_BIN)" release signed

release-notarize: scripts
	@"$(SCRIPT_BIN)" release notarize

appcast: scripts
	@"$(SCRIPT_BIN)" appcast --url "$(URL)" --signature "$(SIGNATURE)"
