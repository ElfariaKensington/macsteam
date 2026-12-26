// Config file parser
#include "config.h"
#include "../util/log.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

_Atomic(sx_config_t *) sx_config_current = NULL;

enum parse_section {
    SEC_NONE = 0,
    SEC_APPS,
    SEC_PACKAGE_IDS,
    SEC_ACHIEVEMENTS,
    SEC_DEPOT_KEYS,
    SEC_ONLINEFIX,
};

static int indent_of(const char *line) {
    int n = 0;
    while (line[n] == ' ') n++;
    return n;
}

static void strip_trailing(char *s) {
    size_t len = strlen(s);
    while (len > 0 && (s[len-1] == '\n' || s[len-1] == '\r' ||
                       s[len-1] == ' '  || s[len-1] == '\t'))
        s[--len] = '\0';
}

static int parse_bool(const char *s) {
    if (!s) return 0;
    while (*s == ' ') s++;
    if (strcasecmp(s, "yes") == 0 || strcasecmp(s, "true") == 0 || strcmp(s, "1") == 0)
        return 1;
    return 0;
}

static const char *value_after_colon(const char *line) {
    const char *colon = strchr(line, ':');
    if (!colon) return NULL;
    colon++;
    while (*colon == ' ' || *colon == '\t') colon++;
    if (*colon == '\0' || *colon == '\n') return NULL;
    return colon;
}

static int section_is(const char *trimmed, const char *key) {
    size_t klen = strlen(key);
    return strncmp(trimmed, key, klen) == 0 && trimmed[klen] == ':';
}

static int key_before_colon(const char *line, char *buf, size_t buf_sz) {
    while (*line == ' ' || *line == '\t') line++;
    const char *colon = strchr(line, ':');
    if (!colon) return -1;
    size_t klen = (size_t)(colon - line);
    if (klen == 0 || klen >= buf_sz) return -1;
    memcpy(buf, line, klen);
    buf[klen] = '\0';
    while (klen > 0 && buf[klen-1] == ' ') buf[--klen] = '\0';
    return 0;
}

static void strip_quotes(char *s) {
    size_t len = strlen(s);
    if (len >= 2 && ((s[0] == '"' && s[len-1] == '"') ||
                     (s[0] == '\'' && s[len-1] == '\''))) {
        memmove(s, s + 1, len - 2);
        s[len - 2] = '\0';
    }
}

static int append_int(int **arr, int *count, int *cap, int value) {
    if (*count >= *cap) {
        int new_cap = (*cap == 0) ? 32 : (*cap * 2);
        int *new_arr = (int *)realloc(*arr, (size_t)new_cap * sizeof(int));
        if (!new_arr) return -1;
        *arr = new_arr;
        *cap = new_cap;
    }
    (*arr)[(*count)++] = value;
    return 0;
}

static sx_ach_app_t *ach_app_find(sx_config_t *cfg, int app_id) {
    for (int i = 0; i < cfg->ach_app_count; i++)
        if (cfg->ach_apps[i].app_id == app_id) return &cfg->ach_apps[i];
    return NULL;
}

static sx_ach_app_t *ach_app_ensure(sx_config_t *cfg, int app_id) {
    sx_ach_app_t *app = ach_app_find(cfg, app_id);
    if (app) return app;
    sx_ach_app_t *grown = (sx_ach_app_t *)realloc(
        cfg->ach_apps, (size_t)(cfg->ach_app_count + 1) * sizeof(*grown));
    if (!grown) return NULL;
    cfg->ach_apps = grown;
    app = &cfg->ach_apps[cfg->ach_app_count++];
    memset(app, 0, sizeof(*app));
    app->app_id = app_id;
    return app;
}

static int ach_app_add_id(sx_ach_app_t *app, const char *id) {
    if (!app || !id) return -1;
    size_t len = strlen(id);
    if (!len || len >= SX_CONFIG_ACH_ID) return -1;
    for (int i = 0; i < app->id_count; i++)
        if (strcmp(app->ids[i], id) == 0) return 0;
    if (app->id_count >= app->id_cap) {
        int cap = app->id_cap ? app->id_cap * 2 : 16;
        char **grown = (char **)realloc(app->ids, (size_t)cap * sizeof(*grown));
        if (!grown) return -1;
        app->ids = grown;
        app->id_cap = cap;
    }
    char *copy = (char *)malloc(len + 1);
    if (!copy) return -1;
    memcpy(copy, id, len + 1);
    app->ids[app->id_count++] = copy;
    return 0;
}

static sx_depot_group_t *dk_group_ensure(sx_config_t *cfg, int app_id) {
    for (int i = 0; i < cfg->dk_count; i++) {
        if (cfg->depot_keys[i].app_id == app_id) return &cfg->depot_keys[i];
    }
    if (cfg->dk_count >= cfg->dk_cap) {
        int cap = cfg->dk_cap ? cfg->dk_cap * 2 : 64;
        sx_depot_group_t *grown = (sx_depot_group_t *)realloc(
            cfg->depot_keys, (size_t)cap * sizeof(*grown));
        if (!grown) return NULL;
        cfg->depot_keys = grown;
        cfg->dk_cap = cap;
    }
    sx_depot_group_t *g = &cfg->depot_keys[cfg->dk_count++];
    memset(g, 0, sizeof(*g));
    g->app_id = app_id;
    return g;
}

static int dk_group_upsert_depot(sx_depot_group_t *g, int depot_id, const char *key) {
    if (!g || !key) return -1;
    for (int i = 0; i < g->depot_count; i++) {
        if (g->depots[i].depot_id == depot_id) {
            snprintf(g->depots[i].key, sizeof(g->depots[i].key), "%s", key);
            return 0;
        }
    }
    if (g->depot_count >= g->depot_cap) {
        int cap = g->depot_cap ? g->depot_cap * 2 : 8;
        sx_depot_entry_t *grown = (sx_depot_entry_t *)realloc(
            g->depots, (size_t)cap * sizeof(*grown));
        if (!grown) return -1;
        g->depots = grown;
        g->depot_cap = cap;
    }
    sx_depot_entry_t *e = &g->depots[g->depot_count++];
    e->depot_id = depot_id;
    snprintf(e->key, sizeof(e->key), "%s", key);
    return 0;
}

int sx_config_load(const char *path, sx_config_t *cfg) {
    if (!path || !cfg) return -1;
    memset(cfg, 0, sizeof(*cfg));

    FILE *f = fopen(path, "r");
    if (!f) {
        SX_ERR("config: cannot open '%s'", path);
        return -1;
    }

    char line[1024];
    enum parse_section section = SEC_NONE;
    int app_cap = 0, pkg_cap = 0;
    int dk_current_app = 0;
    int of_current = -1;
    int ach_current = -1;
    unsigned of_seen = 0;
    int of_invalid = 0;

    while (fgets(line, sizeof(line), f)) {
        strip_trailing(line);
        int indent = indent_of(line);
        const char *trimmed = line + indent;

        if (trimmed[0] == '\0' || trimmed[0] == '#')
            continue;

        if (indent == 0) {
            section = SEC_NONE;
            dk_current_app = 0;
            of_current = -1;
            ach_current = -1;

            if (section_is(trimmed, "OnlineFix")) { section = SEC_ONLINEFIX; continue; }
            if (section_is(trimmed, "Apps"))           { section = SEC_APPS; continue; }
            if (section_is(trimmed, "PackageIds"))      { section = SEC_PACKAGE_IDS; continue; }
            if (section_is(trimmed, "AchievementSpoof")) { section = SEC_ACHIEVEMENTS; continue; }
            if (section_is(trimmed, "DepotKeys"))       { section = SEC_DEPOT_KEYS; continue; }
            const char *val = value_after_colon(trimmed);
            if (val) {
                if (strncmp(trimmed, "HideWhatsNew", 12) == 0)
                    cfg->hide_whats_new = parse_bool(val);
                else if (strncmp(trimmed, "HideCloudErrors:", 16) == 0)
                    cfg->hide_cloud_errors = parse_bool(val);
            }
            continue;
        }

        if (section == SEC_ONLINEFIX) {
            if (of_invalid) continue;
            if (indent == 2) {
                of_current = -1;
                of_seen = 0;
                char key[64], *end = NULL;
                if (key_before_colon(line, key, sizeof(key)) != 0) goto invalid_onlinefix;
                long id = strtol(key, &end, 10);
                if (!*key || *end || id < 1 || id > 0xffffff || id == 480 || value_after_colon(line))
                    goto invalid_onlinefix;
                // Reject duplicate game entries rather than choosing one silently.
                for (int i = 0; i < cfg->onlinefix_count; ++i)
                    if (cfg->onlinefix_games[i].app_id == id) goto invalid_onlinefix;
                void *entries = realloc(cfg->onlinefix_games,
                    (size_t)(cfg->onlinefix_count + 1) * sizeof(*cfg->onlinefix_games));
                if (!entries) goto invalid_onlinefix;
                cfg->onlinefix_games = entries;
                of_current = cfg->onlinefix_count++;
                cfg->onlinefix_games[of_current] = (sx_onlinefix_game_t){(int)id, 0, 1, 1, 1, 1};
            } else if (indent == 4 && of_current >= 0) {
                char key[64];
                if (key_before_colon(line, key, sizeof(key)) != 0) goto invalid_onlinefix;
                const char *val = value_after_colon(line);
                if (!val) goto invalid_onlinefix;
                int on = parse_bool(val);
                if (!on && strcasecmp(val, "no") && strcasecmp(val, "false") && strcmp(val, "0"))
                    goto invalid_onlinefix;
                sx_onlinefix_game_t *g = &cfg->onlinefix_games[of_current];
                const char *keys[] = {"KeepRealAppID", "StartupAppID", "OverlayAppID", "InputAppID", "StatsAppID"};
                int *fields[] = {&g->keep_real_app_id, &g->startup_app_id, &g->overlay_app_id,
                                 &g->input_app_id, &g->stats_app_id};
                size_t k;
                for (k = 0; k < sizeof(keys) / sizeof(keys[0]); ++k)
                    if (!strcmp(key, keys[k])) break;
                if (k == sizeof(keys) / sizeof(keys[0]) || (of_seen & (1u << k)))
                    goto invalid_onlinefix;
                of_seen |= 1u << k;
                *fields[k] = on;
            } else goto invalid_onlinefix;
            continue;

invalid_onlinefix:
            // A typo in this optional feature must not discard the unlock list.
            free(cfg->onlinefix_games);
            cfg->onlinefix_games = NULL;
            cfg->onlinefix_count = 0;
            of_invalid = 1;
            SX_ERR("config: invalid OnlineFix settings in '%s'; routing disabled", path);
            continue;
        }

        if (section == SEC_ACHIEVEMENTS) {
            if (indent == 2) {
                ach_current = -1;
                if (trimmed[0] == '-') {
                    const char *item = trimmed + 1;
                    while (*item == ' ') item++;
                    int id = atoi(item);
                    if (id > 0) {
                        sx_ach_app_t *app = ach_app_ensure(cfg, id);
                        if (app) app->all = 1;
                    }
                    continue;
                }
                char key[64];
                if (key_before_colon(line, key, sizeof(key)) != 0) continue;
                int id = atoi(key);
                if (id <= 0) continue;
                sx_ach_app_t *app = ach_app_ensure(cfg, id);
                if (!app) continue;
                const char *val = value_after_colon(line);
                if (!val) {
                    ach_current = (int)(app - cfg->ach_apps);
                } else if (strcasecmp(val, "all") == 0 || parse_bool(val)) {
                    app->all = 1;
                }
                continue;
            }
            if (indent == 4 && ach_current >= 0 && trimmed[0] == '-') {
                const char *item = trimmed + 1;
                while (*item == ' ' || *item == '\t') item++;
                char id[SX_CONFIG_ACH_ID];
                size_t n = 0;
                while (item[n] && item[n] != ' ' && item[n] != '\t' && item[n] != '#') n++;
                if (n > 0 && n < sizeof(id)) {
                    memcpy(id, item, n);
                    id[n] = '\0';
                    strip_quotes(id);
                    ach_app_add_id(&cfg->ach_apps[ach_current], id);
                }
                continue;
            }
        }

        if (indent == 2) {
            if (trimmed[0] == '-') {
                const char *item = trimmed + 1;
                while (*item == ' ') item++;
                int rc = 0;
                switch (section) {
                case SEC_APPS: {
                    int id = atoi(item);
                    if (id > 0) rc = append_int(&cfg->app_ids, &cfg->app_count, &app_cap, id);
                    break;
                }
                case SEC_PACKAGE_IDS: {
                    int id = atoi(item);
                    if (id > 0) rc = append_int(&cfg->package_ids, &cfg->pkg_count, &pkg_cap, id);
                    break;
                }
                default: break;
                }
                if (rc != 0)
                    SX_ERR("config: out of memory appending list item '%s' (dropped)", item);
                continue;
            }

            if (section == SEC_DEPOT_KEYS) {
                char key[64];
                if (key_before_colon(line, key, sizeof(key)) == 0)
                    dk_current_app = atoi(key);
                continue;
            }
            continue;
        }

        if (indent == 4 && section == SEC_DEPOT_KEYS && dk_current_app > 0) {
            char key[64];
            if (key_before_colon(line, key, sizeof(key)) == 0) {
                const char *val = value_after_colon(line);
                int depot_id = atoi(key);
                if (val && depot_id > 0) {
                    sx_depot_group_t *group = dk_group_ensure(cfg, dk_current_app);
                    if (!group) {
                        SX_ERR("config: out of memory allocating depot_key group for app %d",
                               dk_current_app);
                        continue;
                    }
                    char tmp[67];
                    snprintf(tmp, sizeof(tmp), "%s", val);
                    strip_quotes(tmp);
                    if (dk_group_upsert_depot(group, depot_id, tmp) != 0) {
                        SX_ERR("config: out of memory allocating depot %s for app %d",
                               key, dk_current_app);
                    }
                }
            }
            continue;
        }
    }

    fclose(f);
    SX_LOG("config: loaded '%s'. %d apps, %d pkgs, %d achievement apps, %d depot_key groups",
           path, cfg->app_count, cfg->pkg_count, cfg->ach_app_count, cfg->dk_count);
    return 0;
}

void sx_config_free(sx_config_t *cfg) {
    if (!cfg) return;
    free(cfg->onlinefix_games); cfg->onlinefix_games = NULL; cfg->onlinefix_count = 0;
    free(cfg->app_ids); cfg->app_ids = NULL; cfg->app_count = 0;
    free(cfg->package_ids); cfg->package_ids = NULL; cfg->pkg_count = 0;
    for (int i = 0; i < cfg->ach_app_count; i++) {
        for (int j = 0; j < cfg->ach_apps[i].id_count; j++)
            free(cfg->ach_apps[i].ids[j]);
        free(cfg->ach_apps[i].ids);
    }
    free(cfg->ach_apps); cfg->ach_apps = NULL; cfg->ach_app_count = 0;
    for (int i = 0; i < cfg->dk_count; i++)
        free(cfg->depot_keys[i].depots);
    free(cfg->depot_keys); cfg->depot_keys = NULL; cfg->dk_count = 0; cfg->dk_cap = 0;
}

static int contains_int(const int *values, int count, int target) {
    for (int i = 0; i < count; i++)
        if (values[i] == target) return 1;
    return 0;
}

int sx_config_has_app(sx_config_t *cfg, int app_id) {
    return cfg ? contains_int(cfg->app_ids, cfg->app_count, app_id) : 0;
}

int sx_config_has_package(sx_config_t *cfg, int package_id) {
    return cfg ? contains_int(cfg->package_ids, cfg->pkg_count, package_id) : 0;
}

const sx_ach_app_t *sx_config_achievement_app(sx_config_t *cfg, int app_id) {
    return cfg ? ach_app_find(cfg, app_id) : NULL;
}

int sx_config_wants_achievements(sx_config_t *cfg, int app_id) {
    return sx_config_achievement_app(cfg, app_id) != NULL;
}

int sx_config_achievement_all(sx_config_t *cfg, int app_id) {
    const sx_ach_app_t *app = sx_config_achievement_app(cfg, app_id);
    return app ? app->all : 0;
}

int sx_config_achievement_selected(sx_config_t *cfg, int app_id, const char *ach_id) {
    const sx_ach_app_t *app = sx_config_achievement_app(cfg, app_id);
    if (!app || !ach_id) return 0;
    if (app->all) return 1;
    for (int i = 0; i < app->id_count; i++)
        if (strcmp(app->ids[i], ach_id) == 0) return 1;
    return 0;
}

const sx_depot_group_t *sx_config_depot_group(const sx_config_t *cfg, int app_id) {
    if (!cfg) return NULL;
    for (int i = 0; i < cfg->dk_count; i++) {
        if (cfg->depot_keys[i].app_id == app_id)
            return &cfg->depot_keys[i];
    }
    return NULL;
}

int sx_config_depot_keys_equal(const sx_config_t *a, const sx_config_t *b) {
    if (!a || !b || a->dk_count != b->dk_count) return 0;
    for (int i = 0; i < a->dk_count; i++) {
        const sx_depot_group_t *ga = &a->depot_keys[i];
        const sx_depot_group_t *gb = &b->depot_keys[i];
        if (ga->app_id != gb->app_id || ga->depot_count != gb->depot_count)
            return 0;
        for (int j = 0; j < ga->depot_count; j++) {
            if (ga->depots[j].depot_id != gb->depots[j].depot_id ||
                strcmp(ga->depots[j].key, gb->depots[j].key) != 0)
                return 0;
        }
    }
    return 1;
}

int sx_config_app_depots(sx_config_t *cfg, int app_id, int *out, int max) {
    if (!cfg || !out || max <= 0) return 0;
    int n = 0;
    for (int i = 0; i < cfg->dk_count && n < max; i++) {
        if (cfg->depot_keys[i].app_id != app_id) continue;
        for (int j = 0; j < cfg->depot_keys[i].depot_count && n < max; j++)
            out[n++] = cfg->depot_keys[i].depots[j].depot_id;
    }
    return n;
}

static int copy_key_checked(char *dst, size_t dst_sz, const char *src) {
    size_t n = strlen(src);
    if (dst_sz == 0 || n >= dst_sz) return -1;
    memcpy(dst, src, n + 1);
    return 0;
}

int sx_config_get_depot_key_any(sx_config_t *cfg, int depot_id, char *key_out, size_t key_out_sz) {
    if (!cfg || !key_out) return -1;
    for (int i = 0; i < cfg->dk_count; i++) {
        for (int j = 0; j < cfg->depot_keys[i].depot_count; j++) {
            if (cfg->depot_keys[i].depots[j].depot_id == depot_id)
                return copy_key_checked(key_out, key_out_sz, cfg->depot_keys[i].depots[j].key);
        }
    }
    return -1;
}
