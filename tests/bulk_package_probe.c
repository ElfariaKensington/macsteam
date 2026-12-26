// Bulk config, sorted package injection, depot key injection, and log-once regression tests.
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "config/config.h"
#include "feats/depot.h"
#include "steam_types.h"
#include "util/log.h"

// Include package.c directly so we can supply a deterministic CUtlVector grow helper
// without needing a live steamclient.dylib image.
#include "feats/package.c"

// Mirrors Valve's CPackageInfo::BContainsAppOrDepot (unsigned 32-bit binary search).
static int steam_bsearch_u32(const int32_t *base, int32_t count, uint32_t target) {
    int32_t lo = 0, hi = count - 1;
    while (lo <= hi) {
        int32_t mid = (int32_t)(((uint32_t)lo + (uint32_t)hi) >> 1);
        uint32_t val = (uint32_t)base[mid];
        if (val < target) lo = mid + 1;
        else if (target < val) hi = mid - 1;
        else return 1;
    }
    return 0;
}

static int fake_utlvec_grow(void *v, int grow_by) {
    CUtlVecInt_t *vec = (CUtlVecInt_t *)v;
    int need = vec->count + (grow_by > 0 ? grow_by : 1);
    int cap = vec->cap ? vec->cap : 8;
    while (cap < need) cap *= 2;
    int32_t *nb = (int32_t *)realloc(vec->base, (size_t)cap * sizeof(int32_t));
    if (!nb) return 0;
    vec->base = nb;
    vec->cap = cap;
    return 1;
}

typedef struct {
    void *mem;
    int cap;
    int put;
} fake_utlbuf_t;

static void *fake_buf_ensure(void *buf, int num) {
    fake_utlbuf_t *b = (fake_utlbuf_t *)buf;
    if (b->cap < num) {
        void *m = realloc(b->mem, (size_t)num);
        assert(m != NULL);
        b->mem = m;
        b->cap = num;
    }
    return b->mem;
}

static void *fake_buf_seek_put(void *buf, int seek_type, int offset) {
    fake_utlbuf_t *b = (fake_utlbuf_t *)buf;
    assert(seek_type == 0);
    b->put = offset;
    return b;
}

static void test_bulk_config_and_sorted_package(void) {
    char path[] = "/tmp/macsteam-bulk-pkg-XXXXXX";
    int fd = mkstemp(path);
    assert(fd >= 0);
    FILE *f = fdopen(fd, "w");
    assert(f != NULL);

    fprintf(f, "HideWhatsNew: no\nHideCloudErrors: yes\n\nApps:\n");
    fprintf(f, "  - 0\n  - -5\n"); // invalid IDs must be ignored

    // 120 games * (1 base + 3 DLCs) = 480 apps and 480 DepotKeys groups (> old 256 cap).
    // Game #7 has 200 depots (> old 64 cap). Deliberately written in unsorted order.
    const int n_games = 120;
    for (int i = 0; i < n_games; i++) {
        int base = 100000 + ((i * 37) % n_games) * 10000;
        fprintf(f, "  - %d  # Bulk Game %d\n", base, i);
        for (int c = 1; c <= 3; c++)
            fprintf(f, "  - %d  # DLC %d @%d\n", base + 500 + c * 10, c, base);
    }

    fprintf(f, "\nPackageIds:\n  - 20200\n\nDepotKeys:\n");
    for (int i = 0; i < n_games; i++) {
        int base = 100000 + ((i * 37) % n_games) * 10000;
        fprintf(f, "  %d:\n", base);
        int nd = (i == 7) ? 200 : 2;
        for (int d = 1; d <= nd; d++) {
            fprintf(f, "    %d: %064x\n", base + d, (unsigned)(base + d));
        }
        // Duplicate depot entry with updated key must overwrite in place, not duplicate.
        if (i == 0) {
            fprintf(f, "    %d: \"%064x\"\n", base + 1, 0xdeadbeefU);
            fprintf(f, "    0: %064x\n", 1U); // invalid depot id ignored
        }
        for (int c = 1; c <= 3; c++) {
            int dlc = base + 500 + c * 10;
            fprintf(f, "  %d:\n", dlc);
            fprintf(f, "    %d: '%064x'\n", dlc + 1, (unsigned)(dlc + 1));
        }
    }
    fclose(f);

    sx_config_t cfg, cfg_copy;
    assert(sx_config_load(path, &cfg) == 0);
    assert(sx_config_load(path, &cfg_copy) == 0);
    assert(cfg.app_count == n_games * 4);
    assert(cfg.dk_count == n_games * 4);
    assert(cfg.hide_cloud_errors == 1);
    assert(sx_config_depot_keys_equal(&cfg, &cfg_copy) == 1);

    // Verify large 200-depot group was not truncated at 64.
    int big_app = 100000 + ((7 * 37) % n_games) * 10000;
    const sx_depot_group_t *big_group = sx_config_depot_group(&cfg, big_app);
    assert(big_group != NULL);
    assert(big_group->depot_count == 200);

    // Verify duplicate key updated in place (quoted key stripped cleanly).
    int first_app = 100000;
    const sx_depot_group_t *first_group = sx_config_depot_group(&cfg, first_app);
    assert(first_group != NULL && first_group->depot_count == 2);
    char key_out[65] = {0};
    assert(sx_config_get_depot_key_any(&cfg, first_app + 1, key_out, sizeof(key_out)) == 0);
    char expected_key[65];
    snprintf(expected_key, sizeof(expected_key), "%064x", 0xdeadbeefU);
    assert(strcmp(key_out, expected_key) == 0);

    // Verify equality detects a single key mutation.
    cfg_copy.depot_keys[cfg_copy.dk_count - 1].depots[0].key[0] ^= 1;
    assert(sx_config_depot_keys_equal(&cfg, &cfg_copy) == 0);

    // Inject into pkg 20200 and verify strict ascending sort + 100% binary search hits.
    atomic_store(&sx_config_current, &cfg);
    g_utlvec_grow = fake_utlvec_grow;

    CPackageInfo_t pkg;
    memset(&pkg, 0, sizeof(pkg));
    pkg.packageId = 20200;
    fake_utlvec_grow(&pkg.apps, 1);
    pkg.apps.base[0] = 20200;
    pkg.apps.count = 1;

    sx_pkg_inject(&pkg);

    int expected_depots = (n_games - 1) * 2 + 200 + n_games * 3;
    assert(pkg.apps.count == n_games * 4 + 1);
    assert(pkg.depots.count == expected_depots);

    for (int i = 1; i < pkg.apps.count; i++)
        assert((uint32_t)pkg.apps.base[i - 1] < (uint32_t)pkg.apps.base[i]);
    for (int i = 1; i < pkg.depots.count; i++)
        assert((uint32_t)pkg.depots.base[i - 1] < (uint32_t)pkg.depots.base[i]);

    for (int i = 0; i < cfg.app_count; i++)
        assert(steam_bsearch_u32(pkg.apps.base, pkg.apps.count, (uint32_t)cfg.app_ids[i]));
    for (int i = 0; i < cfg.dk_count; i++) {
        for (int j = 0; j < cfg.depot_keys[i].depot_count; j++) {
            uint32_t did = (uint32_t)cfg.depot_keys[i].depots[j].depot_id;
            assert(steam_bsearch_u32(pkg.depots.base, pkg.depots.count, did));
        }
    }

    // Unconfigured package must not be modified.
    CPackageInfo_t other;
    memset(&other, 0, sizeof(other));
    other.packageId = 99999;
    sx_pkg_inject(&other);
    assert(other.apps.count == 0 && other.depots.count == 0);

    // Depot key injection must work for all 200 depots (> old 128 tracking cap).
    sx_depot_set_helpers((uintptr_t)fake_buf_ensure, (uintptr_t)fake_buf_seek_put);
    fake_utlbuf_t ubuf = {0};
    for (int d = 1; d <= 200; d++) {
        ubuf.put = 0;
        assert(sx_depot_inject_key(&ubuf, (uint32_t)(big_app + d)) == 1);
        assert(ubuf.put == 32);
    }
    // Unconfigured depot returns 0.
    assert(sx_depot_inject_key(&ubuf, 88888888) == 0);
    free(ubuf.mem);

    atomic_store(&sx_config_current, NULL);
    free(pkg.apps.base);
    free(pkg.depots.base);
    sx_config_free(&cfg);
    sx_config_free(&cfg_copy);
    unlink(path);
}

static void test_log_once_large_library(void) {
    static const char site_marker = 0;
    for (unsigned long k = 1; k <= 600; k++) {
        assert(sx_log_once_seen(&site_marker, k) == 1);
    }
    for (unsigned long k = 1; k <= 600; k++) {
        assert(sx_log_once_seen(&site_marker, k) == 0);
    }
}

int main(void) {
    sx_log_level = -1;
    test_bulk_config_and_sorted_package();
    test_log_once_large_library();
    puts("Bulk config, sorted package injection, depot key, and log-once checks passed");
    return 0;
}
