// Package record injection
#include "package.h"
#include "../config/config.h"
#include "../util/log.h"
#include <stdlib.h>

typedef int (*fn_UtlVecGrow)(void *vec, int grow_by);
static fn_UtlVecGrow g_utlvec_grow = NULL;

#define PKGPARSE_GROW_BL_OFF    0x258

static fn_UtlVecGrow decode_bl(uintptr_t bl_site) {
    uint32_t w = *(uint32_t *)bl_site;
    if ((w & 0xFC000000u) != 0x94000000u)
        return NULL;
    int32_t imm26 = (int32_t)(w & 0x03FFFFFFu);
    if (imm26 & 0x02000000)
        imm26 |= 0xFC000000;
    return (fn_UtlVecGrow)(bl_site + ((intptr_t)imm26 << 2));
}

void sx_pkg_set_helpers(uintptr_t pkg_parse) {
    if (!pkg_parse) {
        SX_WARN("[pkg] PkgParse address unresolved, package injection disabled");
        return;
    }
    g_utlvec_grow = decode_bl(pkg_parse + PKGPARSE_GROW_BL_OFF);
    if (g_utlvec_grow) {
        SX_DBG("[pkg] PkgParse: derived UtlVecGrow(sub_F029C) @ %p",
               (void *)g_utlvec_grow);
    } else {
        SX_WARN("[pkg] PkgParse: BL decode failed @ +0x%x, package injection "
                "disabled", PKGPARSE_GROW_BL_OFF);
    }
}

static int utlvec_append_int(CUtlVecInt_t *vec, int32_t val) {
    if (vec->count >= vec->cap) {
        if (!g_utlvec_grow) return 0;
        g_utlvec_grow(vec, (vec->count + 1) - vec->cap);
        if (vec->count >= vec->cap)
            return 0;
    }
    if (!vec->base)
        return 0;
    vec->base[vec->count++] = val;
    return 1;
}

static int cmp_u32(const void *a, const void *b) {
    uint32_t ua = *(const uint32_t *)a;
    uint32_t ub = *(const uint32_t *)b;
    return (ua > ub) - (ua < ub);
}

// Steam's CPackageInfo::BParseFromBuffer sorts both m_vecApps and m_vecDepots
// ascending (uint32_t), and CPackageInfo::BContainsAppOrDepot binary-searches them.
static void utlvec_sort_unique_u32(CUtlVecInt_t *vec) {
    if (!vec || !vec->base || vec->count <= 1) return;
    qsort(vec->base, (size_t)vec->count, sizeof(int32_t), cmp_u32);
    int32_t w = 1;
    for (int32_t r = 1; r < vec->count; r++) {
        if (vec->base[r] != vec->base[w - 1])
            vec->base[w++] = vec->base[r];
    }
    vec->count = w;
}

void sx_pkg_inject(CPackageInfo_t *pkg) {
    sx_config_t *g_cfg = sx_config_current;
    if (!g_cfg) return;

    uint32_t pkgid = pkg->packageId;
    if (!sx_config_has_package(g_cfg, (int)pkgid))
        return;

    int32_t apps_before = pkg->apps.count;
    int32_t depots_before = pkg->depots.count;

    for (int i = 0; i < g_cfg->app_count; i++) {
        uint32_t appid = (uint32_t)g_cfg->app_ids[i];
        if (appid == 0) continue;

        utlvec_append_int(&pkg->apps, (int32_t)appid);

        const sx_depot_group_t *group = sx_config_depot_group(g_cfg, (int)appid);
        if (group) {
            for (int d = 0; d < group->depot_count; d++) {
                if (group->depots[d].depot_id > 0)
                    utlvec_append_int(&pkg->depots, (int32_t)group->depots[d].depot_id);
            }
        }
    }

    utlvec_sort_unique_u32(&pkg->apps);
    utlvec_sort_unique_u32(&pkg->depots);

    int32_t apps_added = pkg->apps.count - apps_before;
    int32_t depots_added = pkg->depots.count - depots_before;

    if (apps_added > 0 || depots_added > 0) {
        SX_LOG("PkgParse: package %u INJECTED %d app(s) + %d depot(s) "
               "(record now has %d apps, %d depots)",
               pkgid, apps_added, depots_added, pkg->apps.count, pkg->depots.count);
    }
}
