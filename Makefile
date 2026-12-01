APP      := Ticker.app
BIN      := .build/release/Ticker
PLIST    := Resources/Info.plist

.PHONY: all build bundle run stop bench clean

all: bundle

build:
	@swift build -c release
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
	@swift package clean
	@rm -rf .build $(APP)

probe: build
	@$(BIN) --sample 5 1000
