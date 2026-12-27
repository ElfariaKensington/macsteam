CC       := clang
CXX      := clang++
ARCH     := arm64
MIN_VER  := 15.0

CFLAGS   := -arch $(ARCH) -mmacosx-version-min=$(MIN_VER) \
            -std=c17 -O2 -Wall -Wextra -Wno-unused-parameter \
            -fPIC -MMD -MP \
            -Isrc -Ivendor -Ivendor/dobby/include -Iout
LDFLAGS  := -arch $(ARCH) -mmacosx-version-min=$(MIN_VER) \
            -dynamiclib -install_name @rpath/macsteam.dylib

FRAMEWORKS := -framework CoreFoundation -framework CFNetwork

DOBBY_REV := 5dfc8546954ce3b3198132ab13fddb89ee92cdd7
DOBBY_DIR := build
DOBBY_STAMP := $(DOBBY_DIR)/.dobby-revision
DOBBY_LIBS := $(DOBBY_DIR)/libdobby.a \
              $(DOBBY_DIR)/builtin-plugin/SymbolResolver/libdobby_symbol_resolver.a \
              $(DOBBY_DIR)/builtin-plugin/SymbolResolver/libmacho_ctx_kit.a \
              $(DOBBY_DIR)/builtin-plugin/SymbolResolver/libshared_cache_ctx_kit.a \
              $(DOBBY_DIR)/external/osbase/libosbase.a \
              $(DOBBY_DIR)/external/logging/liblogging.a

SRCS := src/core/loader.c \
        src/core/steam_build.c \
        src/core/ctx.c \
        src/core/bkv.c \
        src/core/macho.c \
        src/core/reconcile.c \
        src/core/session.c \
        src/core/stats_cache.c \
        src/feats/apps.c \
        src/feats/achievements.c \
        src/feats/dlc.c \
        src/feats/package.c \
        src/feats/license.c \
        src/feats/schema_owners.c \
        src/feats/depot.c \
        src/feats/ticket.c \
        src/util/log.c \
        src/util/file.c \
        src/util/hex.c \
        src/config/config.c \
        src/resolver/aob.c \
        src/resolver/anchor.c \
        src/resolver/sigdb.c \
        src/resolver/resolver.c \
        src/hooks/hooks.c \
        src/hooks/hook_apps.c \
        src/hooks/hook_depot.c \
        src/hooks/hook_dlc.c \
        src/hooks/hook_package.c \
        src/hooks/hook_license.c \
        src/hooks/hook_manifest.c \
        src/hooks/hook_relaunch.c \
        src/hooks/hook_stats.c \
        src/hooks/hook_ticket.c \
        src/hooks/steamui_restore.c \
        src/onlinefix/onlinefix.c \
        src/onlinefix/session.c \
        src/onlinefix/config.c \
        $(wildcard src/onlinefix/patch/universal/*.c) \
        vendor/cJSON.c

OUT_DIR  := out
ARM64_DYLIB := $(OUT_DIR)/macsteam.arm64.dylib
X86_STUB    := $(OUT_DIR)/macsteam.x86_64.dylib
TARGET      := $(OUT_DIR)/macsteam.dylib
OBJS     := $(patsubst %.c,$(OUT_DIR)/%.o,$(SRCS))
DEPS     := $(OBJS:.o=.d)

.PHONY: all clean rebuild test probe

all: $(TARGET)

$(ARM64_DYLIB): $(OBJS) $(DOBBY_STAMP)
	@mkdir -p $(dir $@)
	$(CC) $(LDFLAGS) -o $@ $(OBJS) $(DOBBY_LIBS) $(FRAMEWORKS) -lc++

$(X86_STUB): src/stub_x86_64.c
	@mkdir -p $(dir $@)
	$(CC) -arch x86_64 -mmacosx-version-min=$(MIN_VER) \
		-dynamiclib -install_name @rpath/macsteam.dylib \
		-o $@ $<

$(TARGET): $(ARM64_DYLIB) $(X86_STUB)
	lipo -create $^ -output $@
	codesign -fs - $@
	@echo "==> Built: $@"

$(OBJS): | $(DOBBY_STAMP)

$(OUT_DIR)/%.o: %.c
	@mkdir -p $(dir $@)
	$(CC) $(CFLAGS) -c $< -o $@

clean:
	rm -rf $(OUT_DIR)

rebuild: clean all

PROBE_SRC := tests/config_probe.c
PROBE_BIN := $(OUT_DIR)/tests/config_probe

STATS_PROBE_SRC := tests/stats_resolve_probe.c
STATS_PROBE_BIN := $(OUT_DIR)/tests/stats_resolve_probe

AOB_PROBE_SRC := tests/aob_probe.c
AOB_PROBE_BIN := $(OUT_DIR)/tests/aob_probe

ANCHOR_PROBE_SRC := tests/anchor_probe.c
ANCHOR_PROBE_BIN := $(OUT_DIR)/tests/anchor_probe

SCHEMA_PROBE := $(OUT_DIR)/tests/schema_owners_probe
$(SCHEMA_PROBE): tests/schema_owners_probe.c src/feats/schema_owners.c src/feats/schema_owners.h
	@mkdir -p $(dir $@)
	$(CC) $(CFLAGS) -o $@ tests/schema_owners_probe.c src/util/log.c src/util/file.c $(FRAMEWORKS)
	@echo "==> Built probe: $@"

.PHONY: test-schema-owners
test-schema-owners: $(SCHEMA_PROBE)
	$(SCHEMA_PROBE)

ACH_PROBE_SRC := tests/achievement_probe.c
ACH_PROBE_BIN := $(OUT_DIR)/tests/achievement_probe

ACH_PROBE_DEPS := src/feats/achievements.c src/feats/achievements.h \
                  src/core/bkv.c src/core/bkv.h src/core/stats_cache.c \
                  src/config/config.c src/config/config.h src/constants.h \
                  src/util/log.c src/util/file.c

$(ACH_PROBE_BIN): $(ACH_PROBE_SRC) $(ACH_PROBE_DEPS)
	@mkdir -p $(dir $@)
	$(CC) $(CFLAGS) -o $@ $(ACH_PROBE_SRC) src/feats/achievements.c \
		src/core/bkv.c src/core/stats_cache.c src/config/config.c \
		src/util/log.c src/util/file.c
	@echo "==> Built probe: $@"

.PHONY: test-achievements
test-achievements: $(ACH_PROBE_BIN)
	$(ACH_PROBE_BIN)

probe:
	@if [ -f "$(PROBE_SRC)" ]; then $(MAKE) $(PROBE_BIN); \
	 else echo "==> No local tests, skipping probe."; fi

$(PROBE_BIN): $(PROBE_SRC) src/config/config.c src/util/log.c src/util/file.c src/config/config.h
	@mkdir -p $(dir $@)
	$(CC) -std=c17 -Wall -Wextra -Isrc -o $@ $(PROBE_SRC) src/config/config.c src/util/log.c src/util/file.c
	@echo "==> Built probe: $@"

$(STATS_PROBE_BIN): $(STATS_PROBE_SRC) src/core/stats_cache.c src/util/log.c src/util/file.c
	@mkdir -p $(dir $@)
	$(CC) -std=c17 -Wall -Wextra -Isrc -o $@ $(STATS_PROBE_SRC) src/util/log.c src/util/file.c
	@echo "==> Built probe: $@"

$(AOB_PROBE_BIN): $(AOB_PROBE_SRC) src/resolver/aob.c src/util/log.c src/util/hex.c src/util/file.c src/resolver/aob.h
	@mkdir -p $(dir $@)
	$(CC) -std=c17 -Wall -Wextra -Isrc -o $@ $(AOB_PROBE_SRC) src/util/log.c src/util/hex.c src/util/file.c
	@echo "==> Built probe: $@"

$(ANCHOR_PROBE_BIN): $(ANCHOR_PROBE_SRC) src/resolver/anchor.c src/core/macho.c src/util/log.c src/util/file.c src/resolver/anchor.h
	@mkdir -p $(dir $@)
	$(CC) -std=c17 -Wall -Wextra -Isrc -o $@ $(ANCHOR_PROBE_SRC) src/util/log.c src/util/file.c
	@echo "==> Built probe: $@"

.PHONY: test-package test-ticket test-license test-steamui test-live-refresh
test-package: $(OUT_DIR)/tests/bulk_package_probe
	@$(OUT_DIR)/tests/bulk_package_probe

$(OUT_DIR)/tests/bulk_package_probe: tests/bulk_package_probe.c src/config/config.c src/config/config.h src/feats/package.c src/feats/package.h src/feats/depot.c src/feats/depot.h src/util/hex.c src/util/log.c src/util/file.c
	@mkdir -p $(dir $@)
	$(CC) $(CFLAGS) -o $@ tests/bulk_package_probe.c src/config/config.c src/feats/depot.c src/util/hex.c src/util/log.c src/util/file.c

test-ticket: $(OUT_DIR)/tests/ticket_refresh
	@$(OUT_DIR)/tests/ticket_refresh

$(OUT_DIR)/tests/ticket_refresh: tests/ticket_refresh.c src/hooks/hook_ticket.c
	@mkdir -p $(dir $@)
	$(CC) $(CFLAGS) -o $@ tests/ticket_refresh.c

test-steamui:
	@node scripts/tests/steamui_web_patches.cjs

test-live-refresh: $(OUT_DIR)/tests/hubcap_refresh_test
	@$(OUT_DIR)/tests/hubcap_refresh_test

$(OUT_DIR)/tests/hubcap_refresh_test: scripts/tests/hubcap_refresh.c src/core/reconcile.c src/core/reconcile.h src/config/config.c src/config/config.h
	@mkdir -p $(dir $@)
	$(CC) -std=c17 -Wall -Wextra -Wno-unused-parameter -Isrc -o $@ scripts/tests/hubcap_refresh.c src/config/config.c -framework CoreFoundation

test-license: $(OUT_DIR)/tests/license_probe
	@$(OUT_DIR)/tests/license_probe

$(OUT_DIR)/tests/license_probe: tests/license_probe.c src/feats/license.c src/feats/license.h src/config/config.h src/constants.h src/steam_types.h
	@mkdir -p $(dir $@)
	$(CC) -std=c17 -Wall -Wextra -Isrc -o $@ tests/license_probe.c src/feats/license.c

.PHONY: test-steam-build
test-steam-build: $(OUT_DIR)/tests/steam_build
	@$(OUT_DIR)/tests/steam_build

$(OUT_DIR)/tests/steam_build: scripts/tests/steam_build.c src/core/steam_build.c src/core/steam_build.h src/resolver/sigdb.c src/resolver/sigdb.h src/util/file.c src/util/log.c vendor/cJSON.c
	@mkdir -p $(dir $@)
	$(CC) -std=c17 -Wall -Wextra -Isrc -o $@ $(filter %.c,$^)

test: test-steam-build test-package test-ticket test-onlinefix test-manifest test-license test-achievements test-schema-owners test-steamui test-live-refresh
	@if [ ! -d macsteam-app/Tests ]; then echo "==> No existing app tests, skipping app test suite."; exit 0; fi; \
	 if [ -f "$(PROBE_SRC)" ]; then $(MAKE) $(PROBE_BIN); fi; \
	 if [ -f "$(STATS_PROBE_SRC)" ]; then $(MAKE) $(STATS_PROBE_BIN) && echo "==> Running C stats-resolver probe..." && $(STATS_PROBE_BIN); fi; \
	 if [ -f "$(AOB_PROBE_SRC)" ]; then $(MAKE) $(AOB_PROBE_BIN) && echo "==> Running C aob-scanner probe..." && $(AOB_PROBE_BIN); fi; \
	 if [ -f "$(ANCHOR_PROBE_SRC)" ]; then $(MAKE) $(ANCHOR_PROBE_BIN) && echo "==> Running C anchor-resolver probe..." && MACSTEAM_SCRATCH="$(OUT_DIR)/tests" $(ANCHOR_PROBE_BIN); fi; \
	 echo "==> Running macsteam-app tests..."; \
	 cd macsteam-app && \
	   MACSTEAM_PROBE="$(CURDIR)/$(PROBE_BIN)" \
	   MACSTEAM_CFG="$(HOME)/Library/Application Support/macsteam/config.yaml" \
	   swift test

-include $(DEPS)

.PHONY: dobby
$(DOBBY_STAMP): dobby
	@test -f "$@"

dobby:
	@if [ ! -d vendor/dobby/.git ]; then \
		echo "==> Cloning Dobby..."; \
		git clone https://github.com/jmpews/Dobby.git vendor/dobby; \
	fi
	@if [ "$$(git -C vendor/dobby rev-parse HEAD)" != "$(DOBBY_REV)" ]; then \
		echo "==> Checking out pinned Dobby revision $(DOBBY_REV)..."; \
		git -C vendor/dobby fetch --depth=1 origin $(DOBBY_REV); \
		git -C vendor/dobby checkout --detach $(DOBBY_REV); \
	fi
	@if [ ! -f "$(DOBBY_DIR)/libdobby.a" ] || \
	   [ "$$(cat "$(DOBBY_STAMP)" 2>/dev/null)" != "$(DOBBY_REV)" ]; then \
		echo "==> Building Dobby from source..."; \
		cmake -S vendor/dobby -B "$(DOBBY_DIR)" \
			-DCMAKE_OSX_ARCHITECTURES=arm64 \
			-DCMAKE_OSX_DEPLOYMENT_TARGET=$(MIN_VER) \
			-DDOBBY_DEBUG=OFF \
			-G "Unix Makefiles"; \
		$(MAKE) -C "$(DOBBY_DIR)" -j$$(sysctl -n hw.ncpu); \
		echo "$(DOBBY_REV)" > "$(DOBBY_STAMP)"; \
	fi

ONLINEFIX_PROBE := $(OUT_DIR)/tests/onlinefix_probe
ONLINEFIX_SRCS := src/onlinefix/session.c src/onlinefix/config.c $(wildcard src/onlinefix/patch/universal/*.c)
$(ONLINEFIX_PROBE): tests/onlinefix_probe.c src/onlinefix/onlinefix.c $(ONLINEFIX_SRCS) src/config/config.c src/util/log.c src/util/file.c $(wildcard src/onlinefix/*.h src/onlinefix/patch/*.h) | $(DOBBY_STAMP)
	@mkdir -p $(dir $@)
	$(CC) $(CFLAGS) -o $@ tests/onlinefix_probe.c $(ONLINEFIX_SRCS) src/config/config.c src/util/log.c src/util/file.c

.PHONY: test-onlinefix
$(OUT_DIR)/tests/onlinefix_config: tests/onlinefix_config.swift macsteam-app/Sources/MacsteamApp/MacsteamConfig.swift
	@mkdir -p $(dir $@)
	xcrun swiftc $^ -o $@

test-onlinefix: $(ONLINEFIX_PROBE) $(OUT_DIR)/tests/onlinefix_config
	$(OUT_DIR)/tests/onlinefix_config $(OUT_DIR)/tests/onlinefix-config.yaml
	$(ONLINEFIX_PROBE) $(OUT_DIR)/tests/onlinefix-config.yaml

MANIFEST_PROBE := $(OUT_DIR)/tests/manifest_probe
$(MANIFEST_PROBE): tests/manifest_probe.c src/hooks/hook_manifest.c src/config/config.c src/util/log.c src/util/file.c
	@mkdir -p $(dir $@)
	$(CC) $(CFLAGS) -o $@ tests/manifest_probe.c src/config/config.c src/util/log.c src/util/file.c $(FRAMEWORKS)

.PHONY: test-manifest
test-manifest: $(MANIFEST_PROBE)
	$(MANIFEST_PROBE)
