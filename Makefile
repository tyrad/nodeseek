SHELL := /bin/bash
.SHELLFLAGS := -e -u -o pipefail -c

PROJECT ?= nodeseek.xcodeproj
SCHEME ?= nodeseek
CONFIGURATION ?= Debug
# 本地单测优先复用专用开发机；显式目标和发布验证沿用各自的设备选择。
ifeq ($(MAKECMDGOALS),xcode-test-class)
ifeq ($(strip $(CI)$(SIMULATOR_ID)$(SIMULATOR_NAME)$(SIMULATOR_OS)$(TEST_DESTINATION)$(BUILD_DESTINATION)),)
SIMULATOR_ID := $(shell xcrun simctl list devices available --json 2>/dev/null | jq -r '[.devices[][] | select(.name == "NodeSeek Dev Slim")] | if length == 1 then .[0].udid else empty end' 2>/dev/null)
export SIMULATOR_ID
endif
endif
SIMULATOR_NAME ?= iPhone 16
SIMULATOR_OS ?= 18.0
SIMULATOR_ID ?=
DERIVED_DATA ?= .build/XcodeDerivedData
SOURCE_PACKAGES ?= .build/SourcePackages
XCODE_JOBS ?= 2
XCODE_CACHE ?= 0
XCODE_CACHE_PATH ?= $(HOME)/Library/Developer/Xcode/DerivedData/CompilationCache.noindex
XCODE_CACHE_REMARKS ?= NO
SWIFTLINT ?= swiftlint
SWIFTLINT_CONFIG ?= .swiftlint.yml
export TEST

ifneq ($(strip $(SIMULATOR_ID)),)
TEST_DESTINATION ?= platform=iOS Simulator,id=$(SIMULATOR_ID)
BUILD_DESTINATION ?= platform=iOS Simulator,id=$(SIMULATOR_ID)
else ifneq ($(strip $(SIMULATOR_OS)),)
TEST_DESTINATION ?= platform=iOS Simulator,name=$(SIMULATOR_NAME),OS=$(SIMULATOR_OS)
else
TEST_DESTINATION ?= platform=iOS Simulator,name=$(SIMULATOR_NAME)
endif
BUILD_DESTINATION ?= generic/platform=iOS Simulator

RUNTIME_TEST_CLASSES := \
	NodeSeekServiceTests \
	NodeSeekCommentSubmitterTests \
	CookieBridgeTests \
	HTMLContentRendererTests \
	DTCoreTextHTMLContentRendererTests \
	LoginWebViewControllerTests

XCODE_BASE = \
	-project "$(PROJECT)" \
	-scheme "$(SCHEME)" \
	-configuration "$(CONFIGURATION)" \
	-derivedDataPath "$(DERIVED_DATA)" \
	-clonedSourcePackagesDirPath "$(SOURCE_PACKAGES)" \
	CODE_SIGNING_ALLOWED=NO \
	-parallel-testing-enabled NO \
	-maximum-concurrent-test-simulator-destinations 1

XCODE_BUILD_OPTIONS = $(if $(strip $(XCODE_JOBS)),-jobs "$(XCODE_JOBS)")
XCODE_BUILD_OUTPUT = -quiet

ifeq ($(XCODE_CACHE),1)
# worktree 各自保留 DerivedData，同一份源码在不同目录使用相同的缓存路径前缀。
XCODE_BUILD_OPTIONS += \
	COMPILATION_CACHE_ENABLE_CACHING=YES \
	COMPILATION_CACHE_CAS_PATH="$(XCODE_CACHE_PATH)" \
	COMPILATION_CACHE_ENABLE_DIAGNOSTIC_REMARKS=$(XCODE_CACHE_REMARKS) \
	SWIFT_ENABLE_PREFIX_MAPPING=YES SWIFT_ENABLE_PROJECT_PREFIX_MAPPING=YES \
	CLANG_ENABLE_PREFIX_MAPPING=YES CLANG_ENABLE_PROJECT_PREFIX_MAPPING=YES \
	SWIFT_OTHER_PREFIX_MAPPINGS="$(CURDIR)=/^nodeseek" \
	CLANG_OTHER_PREFIX_MAPPINGS="$(CURDIR)=/^nodeseek" \
	COMPILER_INDEX_STORE_ENABLE=NO INDEX_ENABLE_DATA_STORE=NO
ifeq ($(XCODE_CACHE_REMARKS),YES)
XCODE_BUILD_OUTPUT =
endif
endif

XCODE_BUILD_COMMON = \
	$(XCODE_BASE) \
	-destination "$(BUILD_DESTINATION)" \
	$(XCODE_BUILD_OPTIONS)

# 测试结束后 xcodebuild 默认会跑 simctl diagnose 收集模拟器诊断，常卡到 600 秒超时才退出。
XCODE_TEST_COMMON = \
	$(XCODE_BASE) \
	-destination "$(TEST_DESTINATION)" \
	-collect-test-diagnostics never

.PHONY: help lint lint-fix quality spm-test xcode-build-tests xcode-test-runtime-core xcode-test-core xcode-test-class xcode-test-full

help:
	@printf '%s\n' \
		'Available commands:' \
		'  make help' \
		'  make lint' \
		'  make lint-fix' \
		'  make quality' \
		'  make spm-test' \
		'  make xcode-build-tests' \
		'  make xcode-test-runtime-core' \
		'  make xcode-test-core  # alias' \
		'  make xcode-test-class TEST=NodeSeekServiceTests' \
		'  make xcode-test-class TEST="NodeSeekServiceTests CookieBridgeTests"' \
		'  make xcode-test-class TEST=NodeSeekServiceTests SIMULATOR_NAME="iPhone 16" SIMULATOR_OS=18.0' \
		'  make xcode-test-full' \
		'  make e2e-list  # List case IDs, profiles and account requirements' \
		'  make e2e-case CASE=member-compose' \
		'  make e2e-draft  # Verify local draft recovery and discard after relaunch' \
		'  make e2e-comment  # Publish and edit a real reply in the designated thread' \
		'  make e2e-login  # NodeSeek sign-in and session persistence' \
		'  make e2e-smoke  # Midscene on NodeSeek E2E' \
		'' \
		'Variables:' \
		'  BUILD_DESTINATION defaults to $(BUILD_DESTINATION)' \
		'  TEST_DESTINATION defaults to $(TEST_DESTINATION)' \
		'  SIMULATOR_ID selects the same simulator for build and test; either destination can be overridden.' \
		'  XCODE_JOBS defaults to $(XCODE_JOBS); leave it empty to use the Xcode default.' \
		'  XCODE_CACHE=1 enables cross-worktree compilation caching with Xcode 27+.' \
		'  XCODE_CACHE_PATH overrides the shared cache location; XCODE_CACHE_REMARKS=YES shows cache diagnostics.' \
		'  SWIFTLINT defaults to $(SWIFTLINT), config: $(SWIFTLINT_CONFIG).'

lint:
	@if ! command -v "$(SWIFTLINT)" >/dev/null 2>&1; then \
		echo "SwiftLint not found. Install it with: brew install swiftlint" >&2; \
		exit 127; \
	fi
	$(SWIFTLINT) lint --quiet --config "$(SWIFTLINT_CONFIG)"

lint-fix:
	@if ! command -v "$(SWIFTLINT)" >/dev/null 2>&1; then \
		echo "SwiftLint not found. Install it with: brew install swiftlint" >&2; \
		exit 127; \
	fi
	$(SWIFTLINT) --fix --quiet --config "$(SWIFTLINT_CONFIG)"

quality: lint spm-test

spm-test:
	swift test

xcode-build-tests:
	xcodebuild $(XCODE_BUILD_OUTPUT) build-for-testing $(XCODE_BUILD_COMMON)

xcode-test-runtime-core: xcode-build-tests
	xcodebuild -quiet test-without-building $(XCODE_TEST_COMMON) $(addprefix -only-testing:nodeseekTests/,$(RUNTIME_TEST_CLASSES))

xcode-test-core: xcode-test-runtime-core

xcode-test-class:
	@if [[ -z "$${TEST:-}" ]]; then \
		echo "Usage: make xcode-test-class TEST=\"NodeSeekServiceTests [OtherTests ...]\"" >&2; \
		exit 2; \
	fi
	@for name in $${TEST}; do \
		if [[ ! "$${name}" =~ ^[A-Za-z_][A-Za-z0-9_]*$$ ]]; then \
			echo "Invalid TEST: $${name}" >&2; \
			echo "TEST must be space-separated XCTest class identifiers: letters, numbers, underscore." >&2; \
			exit 2; \
		fi; \
	done
	$(MAKE) xcode-build-tests
	xcodebuild -quiet test-without-building $(XCODE_TEST_COMMON) $(addprefix -only-testing:nodeseekTests/,$(TEST))

xcode-test-full:
	xcodebuild $(XCODE_BUILD_OUTPUT) test $(XCODE_TEST_COMMON) $(XCODE_BUILD_OPTIONS)

.PHONY: e2e-list e2e-case e2e-smoke e2e-login e2e-comment e2e-draft
e2e-list:
	@bash .agents/skills/nodeseek-e2e/scripts/run.sh --list

e2e-case:
	@bash .agents/skills/nodeseek-e2e/scripts/run.sh --case "$$CASE"

e2e-draft:
	E2E_PROFILE=draft bash .agents/skills/nodeseek-e2e/scripts/run.sh

e2e-comment:
	E2E_PROFILE=comment bash .agents/skills/nodeseek-e2e/scripts/run.sh

e2e-login:
	E2E_PROFILE=login bash .agents/skills/nodeseek-e2e/scripts/run.sh

e2e-smoke:
	bash .agents/skills/nodeseek-e2e/scripts/run.sh
