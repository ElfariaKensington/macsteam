// Relaunch persistence
#include "hooks.h"
#include "../util/log.h"

#include <spawn.h>
#include <string.h>
#include <stdint.h>
#include <stdlib.h>
#include <limits.h>
#include <unistd.h>
#include <stdatomic.h>

#define DYLD_INTERPOSE(_replacement, _replacee) \
    __attribute__((used)) static struct { \
        const void *replacement; \
        const void *replacee; \
    } _interpose_##_replacee __attribute__((section("__DATA,__interpose"))) = { \
        (const void *)(uintptr_t)&_replacement, \
        (const void *)(uintptr_t)&_replacee \
    }

static _Atomic int g_relaunch_active = 0;

#define SX_LAUNCHER_APP    "/Applications/macSteam.app"

static int is_open_restart(char *const argv[]) {
    if (!argv || !argv[0] || !argv[1] || !argv[2] || argv[3])
        return 0;
    const char *sh = argv[0];
    const char *base = strrchr(sh, '/');
    base = base ? base + 1 : sh;
    if (strcmp(base, "sh") != 0 && strcmp(base, "bash") != 0)
        return 0;
    if (strcmp(argv[1], "-c") != 0)
        return 0;
    const char *cmd = argv[2];
    return (strstr(cmd, "open -n") != NULL) && (strstr(cmd, "Steam.app") != NULL);
}

static char *build_reinject_cmd(void) {
    const char *app = getenv("MACSTEAM_LAUNCHER_APP");
    if (!app || !app[0]) app = SX_LAUNCHER_APP;

    char *cmd = malloc(PATH_MAX * 2);
    if (!cmd) return NULL;
    snprintf(cmd, PATH_MAX * 2, "sleep 1; open -n '%s'", app);
    return cmd;
}

static int target_keeps_insert(const char *path) {
    if (!path)
        return 1;
    const char *base = strrchr(path, '/');
    base = base ? base + 1 : path;
    return strcmp(base, "steam_osx") == 0;
}

static char **strip_dyld_insert(char *const envp[]) {
    if (!envp) return NULL;

    int count = 0;
    for (int i = 0; envp[i]; i++)
        count++;

    char **clean = malloc(sizeof(char *) * (count + 1));
    if (!clean) return NULL;

    int j = 0;
    for (int i = 0; envp[i]; i++) {
        if (strncmp(envp[i], "DYLD_INSERT_LIBRARIES=", 22) != 0)
            clean[j++] = envp[i];
    }
    clean[j] = NULL;
    return clean;
}

static char **maybe_rewrite(char *const argv[]) {
    if (!is_open_restart(argv))
        return NULL;

    char *newcmd = build_reinject_cmd();
    if (!newcmd) {
        SX_WARN("[relaunch] rewrite alloc failed, passing original open-restart through");
        return NULL;
    }
    SX_LOG("[relaunch] rewriting Steam open-restart -> relaunch via launcher");
    SX_LOG("[relaunch]   was: %s", argv[2]);
    SX_LOG("[relaunch]   now: %s", newcmd);

    char **nv = malloc(sizeof(char *) * 4);
    if (!nv) { free(newcmd); return NULL; }
    nv[0] = argv[0];
    nv[1] = (char *)"-c";
    nv[2] = newcmd;
    nv[3] = NULL;
    return nv;
}

static void free_rewrite(char **nv) {
    if (!nv) return;
    free(nv[2]);
    free(nv);
}

static void trace_exec(const char *api, const char *path, char *const argv[], char *const envp[]) {
    SX_LOG("[relaunch] %s path='%s'", api, path ? path : "(null)");
    if (argv) {
        for (int i = 0; argv[i] && i < 12; i++)
            SX_LOG("[relaunch]   argv[%d]='%s'", i, argv[i]);
    }
    int has_insert = 0, has_bundle = 0;
    if (envp) {
        for (int i = 0; envp[i]; i++) {
            if (strncmp(envp[i], "DYLD_INSERT_LIBRARIES=", 22) == 0) {
                has_insert = 1;
                SX_LOG("[relaunch]   env DYLD_INSERT_LIBRARIES present: %s", envp[i] + 22);
            }
            if (strncmp(envp[i], "STEAM_APP_BUNDLE_PATH=", 22) == 0)
                has_bundle = 1;
        }
    } else {
        SX_LOG("[relaunch]   envp=NULL (inherits current environ)");
    }
    SX_LOG("[relaunch]   -> DYLD_INSERT in envp: %s, STEAM_APP_BUNDLE_PATH: %s%s",
           has_insert ? "YES" : "NO",
           has_bundle ? "YES" : "NO",
           envp ? "" : " (envp NULL, cannot tell from here)");
}

static int hook_execv(const char *path, char *const argv[]) {
    if (!atomic_load_explicit(&g_relaunch_active, memory_order_relaxed))
        return execv(path, argv);
    trace_exec("execv", path, argv, NULL);
    char **nv = maybe_rewrite(argv);
    if (nv) {
        int rc = execv(path, nv);
        free_rewrite(nv);
        return rc;
    }
    return execv(path, argv);
}

static int hook_execve(const char *path, char *const argv[], char *const envp[]) {
    if (!atomic_load_explicit(&g_relaunch_active, memory_order_relaxed))
        return execve(path, argv, envp);
    trace_exec("execve", path, argv, envp);
    char **nv = maybe_rewrite(argv);
    if (nv) {
        int rc = execve(path, nv, envp);
        free_rewrite(nv);
        return rc;
    }
    char **clean_env = target_keeps_insert(path) ? NULL : strip_dyld_insert(envp);
    int rc = execve(path, argv,
                    clean_env ? (char *const *)clean_env : envp);
    free(clean_env);
    return rc;
}

static int hook_posix_spawn(pid_t *pid, const char *path,
                            const posix_spawn_file_actions_t *fa,
                            const posix_spawnattr_t *attr,
                            char *const argv[], char *const envp[]) {
    if (!atomic_load_explicit(&g_relaunch_active, memory_order_relaxed))
        return posix_spawn(pid, path, fa, attr, argv, envp);
    trace_exec("posix_spawn", path, argv, envp);
    char **nv = maybe_rewrite(argv);
    if (nv) {
        int rc = posix_spawn(pid, path, fa, attr, nv, envp);
        free_rewrite(nv);
        return rc;
    }
    char **clean_env = target_keeps_insert(path) ? NULL : strip_dyld_insert(envp);
    int rc = posix_spawn(pid, path, fa, attr, argv,
                         clean_env ? (char *const *)clean_env : envp);
    free(clean_env);
    return rc;
}

DYLD_INTERPOSE(hook_execv, execv);
DYLD_INTERPOSE(hook_execve, execve);
DYLD_INTERPOSE(hook_posix_spawn, posix_spawn);

void sx_hooks_relaunch_install(void) {
    atomic_store_explicit(&g_relaunch_active, 1, memory_order_release);
    SX_LOG("[relaunch] DYLD_INTERPOSE active for execv/execve/posix_spawn");
}
