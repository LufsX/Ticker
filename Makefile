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
RUSTFLAGS_HW := -C force-unwind-tables=no -C symbol-mangling-version=v0
export TMPDIR := $(CURDIR)/.build/tmp
export CLANG_MODULE_CACHE_PATH := $(CURDIR)/.build/ModuleCache
export SWIFTPM_MODULECACHE_OVERRIDE := $(CLANG_MODULE_CACHE_PATH)

.PHONY: all hardware scripts hardware-check build bundle run install stop bench clean probe release-local release-sign release-notarize appcast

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
	@# Retain the LTO object until SwiftPM has generated the release dSYM.
	@# SwiftPM tracks changes to linker arguments, so include the archive digest in the symlink name.
	@digest=$$("$(SCRIPT_BIN)" sha256 "$(RUST_LIB)") && \
		archive="$(CURDIR)/$(RUST_OUT)/libticker_hardware-$$digest.a" && \
		ln -sfn "release/libticker_hardware.a" "$$archive" && \
		swift build -c release --experimental-lto-mode full -Xlinker "$$archive" \
			-Xlinker -object_path_lto -Xlinker "$(TMPDIR)/Ticker-lto.o" \
			--cache-path .build/cache --config-path .build/config --security-path .build/security --manifest-cache local
	@printf 'built %s\n' "$(BIN)"

hardware-check: hardware scripts
	@mkdir -p "$(RUST_OUT)/checks"
	@$(CARGO) test --offline --locked --manifest-path "$(HARDWARE)/Cargo.toml" --target-dir "$(RUST_OUT)"
	@$(CARGO) test --offline --locked --manifest-path "$(SCRIPTS)/Cargo.toml" --target-dir "$(SCRIPT_OUT)"
	@for name in ports report thermal killer; do \
		$(RUSTC) --edition 2024 -O -D warnings "docs/hardware/probes/$$name-smoke.rs" \
			-L "$(RUST_OUT)/release" -lticker_hardware -lframework=IOKit -lframework=CoreFoundation \
			-C link-arg=-Wl,-dead_strip -o "$(RUST_OUT)/checks/$$name" && "$(RUST_OUT)/checks/$$name" || exit; \
	done

bundle: build
	@rm -rf $(APP)
	@mkdir -p $(APP)/Contents/MacOS $(APP)/Contents/Resources
	@/usr/bin/plutil -convert binary1 -o "$(APP)/Contents/Info.plist" "$(PLIST)"
	@/usr/bin/compression_tool -encode -a lzma -i "$(I18N_TSV)" -o "$(APP)/Contents/Resources/i18n.xz"
	@cp $(BIN) $(APP)/Contents/MacOS/Ticker
	@# dyld binds imports from chained fixups. Keep debug symbols in the release dSYM.
	@strip -N $(APP)/Contents/MacOS/Ticker
	@codesign --force --sign - --pagesize "$$(getconf PAGESIZE)" $(APP)
	@printf 'bundled %s (%s)\n' "$(APP)" "$$(du -sh $(APP) | cut -f1)"

run: bundle
	@-pkill -x Ticker 2>/dev/null
	@sleep 0.3
	@open "$(APP)"
	@printf 'launched %s\n' "$(APP)"

install: bundle
	@-pkill -x Ticker 2>/dev/null
	@sleep 0.3
	@mkdir -p "$(INSTALL_DIR)"
	@rm -rf "$(INSTALL_DIR)/$(APP)"
	@ditto "$(APP)" "$(INSTALL_DIR)/$(APP)"
	@open "$(INSTALL_DIR)/$(APP)"
	@printf 'installed %s/%s\n' "$(INSTALL_DIR)" "$(APP)"

stop:
	@-pkill -x Ticker 2>/dev/null
	@echo stopped

bench: bundle scripts
	@"$(SCRIPT_BIN)" bench $(BENCH_SECONDS)

clean:
	@rm -rf .build $(APP)

probe: build
	@$(BIN) --sample 5 1000

release-local: scripts
	@"$(SCRIPT_BIN)" release local

release-sign: scripts
	@"$(SCRIPT_BIN)" release signed

release-notarize: scripts
	@"$(SCRIPT_BIN)" release notarize

appcast: scripts
	@"$(SCRIPT_BIN)" appcast --url "$(URL)" --signature "$(SIGNATURE)"
