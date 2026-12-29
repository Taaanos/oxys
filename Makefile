PROJECT   := App/Oxys.xcodeproj
SCHEME    := Oxys
BUILD_DIR := build
APP       := $(BUILD_DIR)/Build/Products/Release/Oxys.app
# S-6: the same app with the OXYS_* developer hooks compiled in. Only benches and probes use it; it is never shipped.
BENCH_APP := $(BUILD_DIR)/Build/Products/Bench/Oxys.app
BUILD_NUMBER := $(shell git rev-list --count HEAD 2>/dev/null || echo 1)
BUILD_SETTINGS ?=
INSTALL_DIR ?= /Applications
PACKAGES  := $(sort $(dir $(wildcard Packages/*/Package.swift)))
XCODE_QUIET := $(if $(VERBOSE),,-quiet)

.PHONY: help verify build build-debug build-bench install test test-fast test-pkg test-corpus check-boundaries check-arch launch-time corpus manifest bench-folders perf-bench perf-gate perf-selftest perf-report sidecar-stress extract-bench sidecar-gate contrast contrast-quick contrast-selftest screenshots ui-walk ui-walk-compare keys-selftest clean

help:
	@echo "Oxys Makefile targets:"
	@echo ""
	@echo "Build & Test:"
	@echo "  build              Build Release Oxys.app (arm64, quiet; VERBOSE=1 for full logs)"
	@echo "  build-debug        Fast Debug build (quiet; VERBOSE=1 for full logs)"
	@echo "  build-bench        Build Bench configuration (OXYS_DEV_HOOKS enabled, quiet)"
	@echo "  install            Build Release and copy Oxys.app to INSTALL_DIR (default: /Applications)"
	@echo "  verify             Tier 1 commit gate (check-boundaries, test-fast, build-debug)"
	@echo "  test               Run all swift tests across Packages/ (parallel, quiet)"
	@echo "  test-fast          Run fast unit tests, skipping CorpusTests/StressTests"
	@echo "  test-pkg           Run fast tests for one package (PKG=..., optional FILTER=...)"
	@echo "  test-corpus        Run CorpusTests and StressTests sequentially"
	@echo "  check-boundaries   Verify architecture boundaries and Swift safety rules"
	@echo "  check-arch         Verify architectures in Release binary"
	@echo "  clean              Remove build/ and Packages/*/.build"
	@echo ""
	@echo "Performance & Benchmarks:"
	@echo "  launch-time        Measure launch time on Bench build"
	@echo "  perf-bench         Run one scenario (SCENARIO=... FOLDER=...)"
	@echo "  perf-gate          Run full PRD perf suite (FOLDER=..., PERF_GATE_WARM=1)"
	@echo "  perf-selftest      Self-test perf recording script"
	@echo "  perf-report        Print report for TRACE=..."
	@echo "  sidecar-stress     Run 60s/1000-decision sidecar stress test"
	@echo "  sidecar-gate       Run 10,000-write sidecar safety gate"
	@echo "  extract-bench      Benchmark JPEG/HEIC extraction/development (FOLDER=... EXTRA=...)"
	@echo ""
	@echo "Corpus, UI & Contrast:"
	@echo "  corpus             Fetch test corpus and generate manifest"
	@echo "  manifest           Generate TestData/manifest.json"
	@echo "  bench-folders      Build benchmark photo folders"
	@echo "  contrast           Run full contrast probe checks"
	@echo "  contrast-quick     Run quick contrast probe checks"
	@echo "  contrast-selftest  Self-test contrast report script"
	@echo "  screenshots        Capture verified 1600x941 screenshots (FOLDER=..., OUT=..., SPEC=...)"
	@echo "  ui-walk            Run keyboard-only UI walkthrough"
	@echo "  ui-walk-compare    Run Compare mode UI walkthrough"
	@echo "  keys-selftest      Run in-app keymap self-tests"

verify: check-boundaries test-fast build-debug

build:
	xcodebuild $(XCODE_QUIET) -project $(PROJECT) -scheme $(SCHEME) -configuration Release \
		-destination 'platform=macOS,arch=arm64' -derivedDataPath $(BUILD_DIR) \
		CURRENT_PROJECT_VERSION=$(BUILD_NUMBER) SWIFT_TREAT_WARNINGS_AS_ERRORS=YES $(BUILD_SETTINGS) build
	@echo "build (Release): OK"

# Fast loop for edit and check: Debug has no optimizer and compiles per file, so one edit builds in about 3 s (Release: 12 s).
# It gives the same warnings and errors as `build`. Do not use it for timing: perf work needs `build` or `build-bench`.
build-debug:
	xcodebuild $(XCODE_QUIET) -project $(PROJECT) -scheme $(SCHEME) -configuration Debug \
		-destination 'platform=macOS,arch=arm64' -derivedDataPath $(BUILD_DIR) \
		CURRENT_PROJECT_VERSION=1 SWIFT_TREAT_WARNINGS_AS_ERRORS=YES $(BUILD_SETTINGS) build
	@echo "build-debug: OK"

install: build
	rm -rf "$(INSTALL_DIR)/Oxys.app"
	ditto "$(APP)" "$(INSTALL_DIR)/Oxys.app"

test:
	@python3 scripts/run-tests.py --mode full $(if $(VERBOSE),--verbose,)

test-fast:
	@python3 scripts/run-tests.py --mode fast $(if $(VERBOSE),--verbose,)

test-pkg:
	@python3 scripts/run-tests.py --mode fast --pkg "$(PKG)" $(if $(FILTER),--filter "$(FILTER)",) $(if $(VERBOSE),--verbose,)

test-corpus:
	@python3 scripts/run-tests.py --mode corpus $(if $(VERBOSE),--verbose,)

check-boundaries:
	python3 scripts/check-boundaries.py

# Same as `build`, with the OXYS_DEV_HOOKS compile condition (configuration "Bench").
build-bench:
	xcodebuild $(XCODE_QUIET) -project $(PROJECT) -scheme $(SCHEME) -configuration Bench \
		-destination 'platform=macOS,arch=arm64' -derivedDataPath $(BUILD_DIR) \
		CURRENT_PROJECT_VERSION=$(BUILD_NUMBER) SWIFT_TREAT_WARNINGS_AS_ERRORS=YES $(BUILD_SETTINGS) build
	@echo "build-bench: OK"

check-arch: build
	lipo -archs $(APP)/Contents/MacOS/Oxys

launch-time: build-bench
	scripts/launch-time.sh $(BENCH_APP)

# F-02: test corpus and performance harness
corpus:
	scripts/fetch-corpus.sh
	$(MAKE) manifest

manifest:
	cd Packages/Containers && swift build -c release --product CorpusManifest
	Packages/Containers/.build/release/CorpusManifest TestData > TestData/manifest.json
	@jq -r '.[] | [.file[0:48], .format, (.make // "?"), (.model // "?"), ((.megapixels | if . == null then "?" else tostring end) + " MP"), (.previews | map("\(.width)x\(.height)") | join(" "))] | @tsv' TestData/manifest.json

bench-folders: manifest
	scripts/make-bench.sh

# Latency table for a run: scripts/perf-record.sh <app> [seconds] records and prints it;
# `make perf-report TRACE=build/traces/x.trace` prints it for an existing trace.
# M-26: one in-app scenario, e.g. `make perf-bench SCENARIO=nav-cold FOLDER=TestData/bench/24mp-1000`.
# B-51: merged-view Grid navigation benchmark: `make perf-bench SCENARIO=grid-nav FOLDER=<merged-root>`.
perf-bench: build-bench
	scripts/perf-bench.sh $(SCENARIO) $(FOLDER)

# P-01: every scenario in scripts/perf-targets.tsv, 3 runs each, held to the PRD limits; exits 1 on a fail.
# `make perf-gate FOLDER=TestData/bench/real-drone-840`. PERF_GATE_WARM=1 skips the `sudo purge` prompts.
perf-gate: build-bench
	scripts/perf-gate.sh $(FOLDER)

perf-selftest:
	scripts/perf-record.sh --selftest

perf-report:
	scripts/perf-record.sh --report $(TRACE)

# M-08: 1,000 random decisions over a minute through the write queue, then every sidecar is checked.
sidecar-stress:
	cd Packages/Sidecar && swift run -c release SidecarStress stress 60 1000

# V-13: extracts the embedded JPEGs of every RAW in FOLDER (default: the hires bench folder), times it against
# `cp -R` of the same bytes. EXTRA=--exact for exact bytes; EXTRA=--limit=500 takes the first 500 files (P-10); EXTRA=--verify with PREVIEW_ORACLE set compares with the oracle.
# V-21: EXTRA=--developed=jpeg or --developed=heic develops each RAW instead and checks the output against its source.
extract-bench:
	cd Packages/Library && swift run -c release ExtractBench $(abspath $(or $(FOLDER),TestData/bench/hires-1000)) $(EXTRA)

# M-25: 10,000 real file writes with outside writers and killed writers; exits 1 on any damage.
sidecar-gate:
	cd Packages/Sidecar && swift build -c release --product SidecarStress && .build/release/SidecarStress gate Tests/Fixtures/xmp/hand-written/lightroom-style-crs-3star-red.xmp 10000

# D-01: every label on the photo over the test frames, in Loupe and Compare; writes docs/design/contrast.md, exits 1 on a fail.
# The terminal needs the Screen Recording permission once. Run again with Reduce Transparency and Increase Contrast on.
contrast: build-bench
	scripts/contrast.sh

# The same probe on the white and yellow frames only (16 captures, no edge positions); the report goes to build/contrast/<time>/docs.
contrast-quick: build-bench
	QUICK=1 scripts/contrast.sh

contrast-selftest:
	python3 scripts/contrast-report.py --selftest

screenshots: build-bench
	@test -n "$(FOLDER)" || { echo "Usage: make screenshots FOLDER=<path> [OUT=<dir>] [SPEC=<spec.json>] [OPTIMIZE=1]" >&2; exit 2; }
	OUT="$(OUT)" SPEC="$(SPEC)" OPTIMIZE="$(OPTIMIZE)" scripts/capture-screenshots.sh "$(FOLDER)" "$(BENCH_APP)"

clean:
	rm -rf $(BUILD_DIR) Packages/*/.build

# Key-only walk of the core workflow against the built app (needs Accessibility permission for the terminal).
ui-walk:
	scripts/ui-walk.sh

ui-walk-compare:
	scripts/ui-walk-compare.sh

# V-14: the keymap checks inside the running app (key events built in code; no Accessibility permission needed).
keys-selftest: build-bench
	scripts/keys-selftest.sh $(BENCH_APP)
