// DYLD_INSERT_LIBRARIES entry point.
#include "../version.h"
#include "../util/log.h"
#include "../util/file.h"
#include "../config/config.h"
#include "../resolver/resolver.h"
#include "steam_build.h"
#include "../core/macho.h"
#include "../core/reconcile.h"
#include "../hooks/hooks.h"
#include "../hooks/steamui.h"
#include "../feats/achievements.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <pthread.h>
#include <stdint.h>
#include <sys/stat.h>
#include <CoreFoundation/CoreFoundation.h>
#include <mach-o/dyld.h>
#include <libgen.h>
#include <spawn.h>
#include <fcntl.h>

#define STEAMCLIENT_DYLIB   "steamclient.dylib"
#define WAIT_TIMEOUT_MS     60000   // 60s, bootstrapper may take a while

__attribute__((visibility("default"))) const char *macsteam_version(void) {
    return MACSTEAM_VERSION;
}


static void unlink_sentinel(const char *dir, const char *name) {
    char path[1024];
    snprintf(path, sizeof(path), "%s/%s", dir, name);
    if (unlink(path) == 0)
        SX_LOG("removed sentinel: %s", path);
}

// these two files force a redownload if left in place, so they must go
static void remove_crash_sentinel(void) {
    char exe_path[1024];
    uint32_t exe_size = sizeof(exe_path);
    if (_NSGetExecutablePath(exe_path, &exe_size) != 0) {
        SX_WARN("_NSGetExecutablePath failed");
        return;
    }

    char dir_buf[1024];
    strncpy(dir_buf, exe_path, sizeof(dir_buf) - 1);
    dir_buf[sizeof(dir_buf) - 1] = '\0';
    char *dir = dirname(dir_buf);

    SX_LOG("sentinel check dir: %s", dir);
    unlink_sentinel(dir, ".crash");
    unlink_sentinel(dir, ".forceupdate");
}

// hook_PkgParse is the ownership hook, but Steam only calls it when it parses a
// new package. So this tampers with pkg 20200 to break the cache, which makes
// the hook fire. 20200 is repaired by reconcile.c.
static const uint8_t PKG_VDF_CLEAN[] = {
    0xE8, 0x4E, 0x00, 0x00, 0x02,
    'b', 'i', 'l', 'l', 'i', 'n', 'g', 't', 'y', 'p', 'e'
};
static const uint8_t PKG_VDF_CORRUPT[] = { 0x20, 0x20, 0x01, 0x00 };

static void corrupt_packageinfo_vdf(void) {
    const char *home = sx_resolve_home();
    if (!home) return;

    char path[1024];
    sx_steam_appcache_path(path, sizeof(path), home, "packageinfo.vdf");

    int rc = sx_file_patch_bytes(path, PKG_VDF_CLEAN, sizeof(PKG_VDF_CLEAN),
                                 PKG_VDF_CORRUPT, sizeof(PKG_VDF_CORRUPT));
    if (rc == 1)
        SX_LOG("packageinfo.vdf: corrupted pkg 20200 (will refetch + re-parse)");
    else if (rc == 0)
        SX_LOG("packageinfo.vdf: already corrupted or not found (ok)");
    else
        SX_WARN("packageinfo.vdf: patch failed");
}

// Only the worker that sees the real client displays this alert. The
// bootstrapper, helpers and the main Steam thread never wait for a response.
static void unsupported_steam(uint64_t build) {
    SX_ERR("unsupported Steam build %llu, macSteam is inactive", (unsigned long long)build);
    CFStringRef reason = build
        ? CFStringCreateWithFormat(NULL, NULL, CFSTR("This copy of macSteam has no usable signatures for Steam build %llu."), (unsigned long long)build)
        : CFRetain(CFSTR("macSteam could not identify your Steam build."));
    CFStringRef message = CFStringCreateWithFormat(NULL, NULL,
        CFSTR("%@ Steam can continue without macSteam.\n\nQuit Steam and open macSteam Config. "
              "On the Steam page, choose Update, Downgrade or Restore to install the supported build. "
              "If you already have that build, reinstall macSteam. Then reopen Steam."), reason);
    CFRelease(reason);
    CFOptionFlags response = 0;
    SInt32 status = CFUserNotificationDisplayAlert(0, kCFUserNotificationCautionAlertLevel,
        NULL, NULL, NULL, CFSTR("Unsupported Steam version"), message,
        CFSTR("OK"), NULL, NULL, &response);
    CFRelease(message);
    if (status != 0) SX_WARN("could not display Steam compatibility alert (%d)", (int)status);
}

static void start_hubcap_bridge(void);

static int steamclient_already_loaded(void) {
    uint32_t count = _dyld_image_count();
    for (uint32_t i = 0; i < count; i++) {
        const char *img = _dyld_get_image_name(i);
        if (img && strstr(img, STEAMCLIENT_DYLIB))
            return 1;
    }
    return 0;
}

static void setup_library_refresh(const sx_resolve_result_t *resolved,
                                         const sx_config_t *cfg) {
    sx_reconcile_set_addrs(
        sx_resolve_find(resolved, "CSteamEngine::SwitchAppPackageCache__anchor_for_engine_global_ref__inferred"),
        sx_resolve_find(resolved, "CPackageInfoCache::ClearMap"),
        sx_resolve_find(resolved, "CPackageInfoCache::ReadFromDisk"));

    sx_reconcile_set_library_refresh_fns(
        sx_resolve_find(resolved, "CUserAppManager::MarkAppDirty"),
        sx_resolve_find(resolved, "CUserAppManager::RecomputeSubscribedApps"),
        sx_resolve_find(resolved, "CUserAppManager::EmitAppLicensesChanged"));

    sx_reconcile_set_library_refresh_apps(cfg->app_ids, cfg->app_count);

    sx_reconcile_arm_library_refresh();

    sx_reconcile_enable_live_reload();
}

static void *loader_worker(void *unused) {
    (void)unused;

    int late_injection = steamclient_already_loaded();
    if (late_injection)
        SX_LOG("LATE injection detected (%s already resident). "
               "Package-cache reconcile will run after hooks install",
               STEAMCLIENT_DYLIB);

    SX_LOG("waiting for %s to load...", STEAMCLIENT_DYLIB);

    const struct mach_header_64 *mh = NULL;
    intptr_t slide = 0;
    char dylib_path[1024] = {0};

    if (sx_wait_for_image_ex(STEAMCLIENT_DYLIB, WAIT_TIMEOUT_MS, &mh, &slide,
                             dylib_path, sizeof(dylib_path)) != 0) {
        SX_LOG("%s not found after %d ms (bootstrapper phase, "
               "hooks will install in relaunched client)", STEAMCLIENT_DYLIB, WAIT_TIMEOUT_MS);
        return NULL;
    }

    uintptr_t text_base = 0;
    size_t text_size = 0;

    if (sx_get_segment(mh, slide, "__TEXT", &text_base, &text_size) != 0) {
        SX_ERR("__TEXT segment not found in %s", STEAMCLIENT_DYLIB);
        return NULL;
    }

    SX_LOG("%s loaded: __TEXT @ 0x%lx (%zu bytes), slide=0x%lx",
           STEAMCLIENT_DYLIB, (unsigned long)text_base,
           text_size, (unsigned long)slide);

    uint64_t running_build = sx_steam_build(dylib_path);
    sx_sigdb_t sigdb = {0};
    if (sx_steam_profile(running_build, &sigdb) != 0) {
        unsupported_steam(running_build);
        return NULL;
    }

    sx_resolve_result_t resolved = {0};
    int resolved_count = sx_resolve_all_ex(mh, slide, dylib_path, &sigdb, &resolved);
    SX_LOG("signatures: %d/%d resolved", resolved_count, sigdb.sig_count);
    if (resolved_count <= 0) {
        sx_resolve_result_free(&resolved);
        sx_sigdb_free(&sigdb);
        unsupported_steam(running_build);
        return NULL;
    }

    // Keep even the early cache and UI work behind the compatibility check.
    start_hubcap_bridge();
    remove_crash_sentinel();
    sx_steamui_restore_disk();
    corrupt_packageinfo_vdf();

    static sx_config_t cfg = {0};

    char config_path[512];
    sx_file_config_path(config_path, sizeof(config_path));

    if (sx_config_load(config_path, &cfg) != 0) {
        SX_WARN("config not loaded from %s, running with no managed apps", config_path);
    } else {
        SX_LOG("config loaded: %d apps, %d packages, %d depot key groups",
               cfg.app_count, cfg.pkg_count, cfg.dk_count);
    }

    sx_config_current = &cfg;

    // Patch stats caches before Steam's first game launch. Idempotent and
    // skipped per-app when no schema/cache exists yet.
    sx_ach_spoof_startup_sync();
    sx_ach_spoof_start_watcher();

    int total = 0;
    int installed = sx_hooks_install_all(&resolved, &total);

    SX_LOG("=== macsteam ready: %d/%d hooks installed ===", installed, total);

    if (installed == 0)
        SX_WARN("no hooks installed, check signature database and config");

    // On late injection GetSubscribedApps already occured
    sx_hooks_apps_force_ready();

    setup_library_refresh(&resolved, &cfg);
    if (late_injection)
        sx_reconcile_arm_after_inject();

    sx_resolve_result_free(&resolved);
    sx_sigdb_free(&sigdb);

    return NULL;
}

// The config app registers its actual executable location, so relocated installs
// work too. Run its bridge without an application window or injected environment.
static void start_hubcap_bridge(void) {
    const char *home = sx_resolve_home();
    if (!home) return;
    char path[1024], executable[4096] = {0};
    sx_macsteam_support_path(path, sizeof(path), home, "hubcap-bridge.path");
    FILE *file = fopen(path, "r");
    if (!file) return;
    size_t len = fread(executable, 1, sizeof(executable) - 1, file);
    fclose(file);
    if (!len || executable[0] != '/' || access(executable, X_OK) != 0) return;
    // steamui checks the marker in the unbundled client working directory.
    snprintf(path, sizeof(path), "%s/Library/Application Support/Steam/Steam.AppBundle/Steam/Contents/MacOS/.cef-enable-remote-debugging", home);
    int fd = open(path, O_WRONLY | O_CREAT, 0600);
    if (fd >= 0) close(fd);
    extern char **environ;
    size_t count = 0;
    while (environ[count]) count++;
    char **env = calloc(count + 1, sizeof(char *));
    if (!env) return;
    size_t n = 0;
    for (size_t i = 0; i < count; i++) {
        if (strncmp(environ[i], "DYLD_INSERT_LIBRARIES=", sizeof("DYLD_INSERT_LIBRARIES=") - 1) == 0 ||
            strncmp(environ[i], "STEAM_APP_BUNDLE_PATH=", sizeof("STEAM_APP_BUNDLE_PATH=") - 1) == 0) continue;
        env[n++] = environ[i];
    }
    char *args[] = {executable, "--hubcap-store-bridge", NULL};
    pid_t pid;
    int rc = posix_spawn(&pid, executable, NULL, NULL, args, env);
    free(env);
    if (rc != 0) SX_WARN("[hubcap] could not start Store bridge: %s", strerror(rc));
}

__attribute__((constructor))
static void sx_init(void) {
    sx_log_init();

    // Loading into helper processes breaks CCrossProcessPipe.
    {
        const char *pn = getprogname();
        if (!pn || strcmp(pn, "steam_osx") != 0) {
            SX_LOG("macsteam inert in helper process '%s' (pid %d), not steam_osx",
                   pn ? pn : "(null)", getpid());
            return;
        }
    }

    SX_LOG("macsteam loaded into %s (pid %d)", getprogname(), getpid());
    {
        const char *ins = getenv("DYLD_INSERT_LIBRARIES");
        if (ins && ins[0])
            SX_LOG("DYLD_INSERT_LIBRARIES=%s", ins);
    }

    pthread_t t;
    if (pthread_create(&t, NULL, loader_worker, NULL) == 0) {
        pthread_detach(t);
    } else {
        SX_ERR("failed to create loader thread");
    }
}

__attribute__((destructor))
static void sx_fini(void) {
    SX_LOG("macsteam unloading, leaving hooks in place (OS reclaims on exit)");
}
