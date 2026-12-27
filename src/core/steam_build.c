#include "steam_build.h"
#include "../util/file.h"

#include <errno.h>
#include <limits.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>

static uint64_t manifest_version(const uint8_t *data, size_t len) {
    static const char key[] = "\"version\"";
    size_t i = 0;
    while (i < len) {
        while (i < len && (data[i] == ' ' || data[i] == '\t')) i++;
        if (len - i >= sizeof(key) - 1 && !memcmp(data + i, key, sizeof(key) - 1)) {
            i += sizeof(key) - 1;
            while (i < len && (data[i] == ' ' || data[i] == '\t')) i++;
            if (i >= len || data[i++] != '"' || i >= len || data[i] == '0') return 0;
            uint64_t build = 0;
            while (i < len && data[i] >= '0' && data[i] <= '9') {
                unsigned digit = data[i++] - '0';
                if (build > (UINT64_MAX - digit) / 10) return 0;
                build = build * 10 + digit;
            }
            if (i >= len || data[i++] != '"') return 0;
            while (i < len && (data[i] == ' ' || data[i] == '\t')) i++;
            return i == len || data[i] == '\r' || data[i] == '\n' ? build : 0;
        }
        while (i < len && data[i] != '\r' && data[i] != '\n') i++;
        if (i < len) i++;
    }
    return 0;
}

uint64_t sx_steam_build(const char *client_path) {
    // Same priority as MacCrab.detectedVersion. An unreadable preferred
    // manifest is not permission to use a potentially stale lower priority one.
    static const char *names[] = {
        "steam_client_signed-2_osx.manifest",
        "steam_client_signed_osx.manifest",
        "steam_client_osx.manifest",
    };
    const char *slash = client_path ? strrchr(client_path, '/') : NULL;
    if (!slash || strcmp(slash + 1, "steamclient.dylib") != 0) return 0;
    for (size_t i = 0; i < sizeof(names) / sizeof(names[0]); i++) {
        char path[PATH_MAX];
        int n = snprintf(path, sizeof(path), "%.*s/package/%s",
                         (int)(slash - client_path), client_path, names[i]);
        if (n < 0 || (size_t)n >= sizeof(path)) return 0;
        struct stat st;
        if (stat(path, &st) != 0 && errno == ENOENT) continue;
        size_t len = 0;
        uint8_t *data = sx_slurp_file(path, &len);
        if (!data) return 0;
        uint64_t build = manifest_version(data, len);
        free(data);
        return build;
    }
    return 0;
}

int sx_steam_profile(uint64_t build, sx_sigdb_t *out) {
    if (!build || !out) return -1;
    const char *path = getenv("MACSTEAM_SIG");
    char file[PATH_MAX];
    if (!path || !*path) {
        const char *home = sx_resolve_home();
        if (!home) return -1;
        int n = snprintf(file, sizeof(file),
                         "%s/Library/Application Support/macsteam/signatures/macos.arm64/%llu.json",
                         home, (unsigned long long)build);
        if (n < 0 || (size_t)n >= sizeof(file)) return -1;
        path = file;
    }
    // An explicit profile override must match too.
    if (sx_sigdb_load(path, out) != 0) return -1;
    if (out->steam_build == build && out->sig_count > 0) return 0;
    sx_sigdb_free(out);
    return -1;
}
