# ChargeGuard — common development tasks. Run `make help` for a summary.
#
# Variables you can override:
#   SCRATCH=.build-me        Swift build directory (default .build)
#   SNAPSHOT_DIR=dir         where `make snapshots` writes PNGs (default build/snapshots)
#   FILTER=popover           only render snapshots whose name contains this text
#   DRYRUN_SECONDS=60        how long `make dryrun` keeps the helper running (default 30)

SWIFT          ?= swift
SCRATCH        ?= .build
SNAPSHOT_DIR   ?= build/snapshots
FILTER         ?=
DRYRUN_SECONDS ?= 30

SWIFT_FLAGS := --scratch-path $(SCRATCH)

.PHONY: all help build release test app icon snapshots dryrun lint clean

all: build

help:
	@echo "make build      Debug build of every product"
	@echo "make release    Release build of every product"
	@echo "make test       Run the unit tests"
	@echo "make app        Build and sign build/ChargeGuard.app (scripts/build_app.sh)"
	@echo "make icon       Redraw Resources/AppIcon.png and AppIcon.icns"
	@echo "make snapshots  Render every UI page to PNG in $(SNAPSHOT_DIR)"
	@echo "make dryrun     Run the helper in dry-run mode as you (no hardware writes)"
	@echo "make lint       Syntax-check the shell scripts and property lists"
	@echo "make clean      Remove build/ and the Swift build directory"

build:
	$(SWIFT) build $(SWIFT_FLAGS)

release:
	$(SWIFT) build -c release $(SWIFT_FLAGS)

test:
	$(SWIFT) test $(SWIFT_FLAGS)

app:
	scripts/build_app.sh --scratch-path "$(SCRATCH)"

icon:
	$(SWIFT) scripts/make_icon.swift Resources build/icon

snapshots:
	$(SWIFT) build $(SWIFT_FLAGS) --product ui-snapshots
	"$$($(SWIFT) build $(SWIFT_FLAGS) --show-bin-path)/ui-snapshots" "$(SNAPSHOT_DIR)" $(FILTER)
	@echo "Snapshots are in $(SNAPSHOT_DIR)"

dryrun:
	scripts/dryrun.sh --scratch-path "$(SCRATCH)" --seconds "$(DRYRUN_SECONDS)"

lint:
	@for f in scripts/*.sh; do bash -n "$$f" && echo "bash -n $$f: OK"; done
	@plutil -lint Resources/*.plist
	@if command -v shellcheck >/dev/null 2>&1; then shellcheck scripts/*.sh; \
	else echo "shellcheck not installed — skipped (brew install shellcheck)"; fi

clean:
	rm -rf build
	$(SWIFT) package $(SWIFT_FLAGS) clean
