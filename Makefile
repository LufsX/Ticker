APP      := Ticker.app
BIN      := .build/release/Ticker
PLIST    := Resources/Info.plist
export TMPDIR := $(CURDIR)/.build/tmp
export CLANG_MODULE_CACHE_PATH := $(CURDIR)/.build/ModuleCache
export SWIFTPM_MODULECACHE_OVERRIDE := $(CLANG_MODULE_CACHE_PATH)

.PHONY: all build bundle run stop bench clean

all: bundle

build:
	@mkdir -p "$(TMPDIR)"
	@swift build -c release --cache-path .build/cache --config-path .build/config --security-path .build/security --manifest-cache local
	@printf 'built %s\n' "$(BIN)"

bundle: build
	@rm -rf $(APP)
	@mkdir -p $(APP)/Contents/MacOS $(APP)/Contents/Resources
	@cp $(PLIST) $(APP)/Contents/Info.plist
	@cp $(BIN) $(APP)/Contents/MacOS/Ticker
	@strip -x $(APP)/Contents/MacOS/Ticker
	@codesign --force --sign - $(APP)
	@printf 'bundled %s (%s)\n' "$(APP)" "$$(du -sh $(APP) | cut -f1)"

run: bundle
	@-pkill -x Ticker 2>/dev/null
	@sleep 0.3
	@open "$(APP)"
	@printf 'launched %s\n' "$(APP)"

stop:
	@-pkill -x Ticker 2>/dev/null
	@echo stopped

bench: bundle
	@bash Scripts/bench.sh

clean:
	@rm -rf .build $(APP)

probe: build
	@$(BIN) --sample 5 1000

.PHONY: release-local release-sign release-notarize
release-local:
	@bash Scripts/release.sh local

release-sign:
	@bash Scripts/release.sh signed

release-notarize:
	@bash Scripts/release.sh notarize
