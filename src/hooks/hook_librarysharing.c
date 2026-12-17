// Hide the shared-library owner row and legacy-sharing retirement notice.
#include "hooks.h"
#include "../util/file.h"
#include "../util/log.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// Steam's minified sp.js renames its identifiers every build, so the rows are located by
// their stable CSS-module keys instead of a fixed string. Each row looks like
//     className:(0,<a>.<b>)(<c>().Row,<c>().<Key>),
// and is overwritten in place with `style:{display:"none"},` plus space padding. Every byte
// offset and the file size stay the same, which is what Steam's startup verifier checks;
// never rewrite the file as text.
#define SX_CLASS_PREFIX     "className:(0,"
#define SX_MAX_ROW_SPAN     96

static const char *const kRowKeys[] = { "SharedLibrary", "OldSharingWarning" };
static const char kHidden[] = "style:{display:\"none\"},";
static const char kReturnNull[] = "return null;";

// Find the closing ')' matching the '(' at `open` inside `buf[0..fsize)`.
static const uint8_t *find_matching_paren(const uint8_t *buf, size_t fsize, const uint8_t *open) {
    int depth = 0;
    uint8_t quote = 0;
    const uint8_t *end = buf + fsize;
    for (const uint8_t *p = open; p < end; p++) {
        uint8_t c = *p;
        if (quote) {
            if (c == '\\' && p + 1 < end) { p++; continue; }
            if (c == quote) quote = 0;
            continue;
        }
        if (c == '\'' || c == '"' || c == '`') { quote = c; continue; }
        if (c == '(') depth++;
        else if (c == ')' && --depth == 0) return p;
    }
    return NULL;
}

// If `p` (pointing at ".<Key>),") ends a row expression, return its start, else NULL.
static uint8_t *row_start(uint8_t *buf, uint8_t *p) {
    size_t lo = (size_t)(p - buf) > SX_MAX_ROW_SPAN ? SX_MAX_ROW_SPAN : (size_t)(p - buf);
    size_t plen = sizeof(SX_CLASS_PREFIX) - 1;
    for (size_t back = plen; back <= lo; back++) {
        uint8_t *s = p - back;
        if (memcmp(s, SX_CLASS_PREFIX, plen) != 0)
            continue;
        // The span between must be one plain call chain: no braces or statement breaks.
        for (uint8_t *q = s + plen; q < p; q++)
            if (*q == '{' || *q == '}' || *q == ';' || *q == '"' || *q == '\n')
                return NULL;
        return s;
    }
    return NULL;
}

void sx_librarysharing_patch_installed_js(void) {
    const char *home = sx_resolve_home();
    if (!home)
        return;

    char path[2048];
    if (sx_file_steamui_main_js(home, path, sizeof(path)) != 0)
        return;

    size_t fsize = 0;
    uint8_t *buf = sx_slurp_file(path, &fsize);
    if (!buf)
        return;

    size_t offs[16], lens[16];
    const char *reps[16];
    int found = 0;
    for (size_t k = 0; k < sizeof(kRowKeys) / sizeof(kRowKeys[0]); k++) {
        char needle[64];
        int nl = snprintf(needle, sizeof(needle), ".%s),", kRowKeys[k]);
        for (size_t i = 0; i + (size_t)nl <= fsize && found < 16; i++) {
            if (buf[i] != '.' || memcmp(buf + i, needle, (size_t)nl) != 0)
                continue;
            uint8_t *start = row_start(buf, buf + i);
            if (!start)
                continue;
            size_t len = (size_t)(buf + i + (size_t)nl - start);
            if (len < sizeof(kHidden) - 1)
                continue;
            offs[found] = (size_t)(start - buf);
            lens[found] = len;
            reps[found] = kHidden;
            found++;
        }
    }

    // Steam 1797451042+ inlines CSS module class names in Vite/Rolldown chunks; locate the
    // shared-library component by its stable localization keys and short-circuit its return.
    // Skip this fallback on legacy Webpack sp.js (which carries the CSS-module map and may
    // already have its rows hidden in place on a previous launch).
    if (!found && !memmem(buf, fsize, "OldSharingWarning:\"", 19)) {
        static const char kWarnKey[] = "#FamilyGroup_OldSharingWarning";
        static const char kLenderKey[] = "#AppProperties_ChoosePreferredLender";
        static const char kRetPrefix[] = "return(0,";
        const uint8_t *warn = (const uint8_t *)memmem(buf, fsize, kWarnKey, sizeof(kWarnKey) - 1);
        if (warn) {
            size_t back_max = (size_t)(warn - buf) > 1024 ? 1024 : (size_t)(warn - buf);
            const uint8_t *ret = NULL;
            for (size_t back = sizeof(kRetPrefix) - 1; back <= back_max; back++) {
                const uint8_t *cand = warn - back;
                if (memcmp(cand, kRetPrefix, sizeof(kRetPrefix) - 1) == 0) {
                    ret = cand;
                    break;
                }
            }
            if (ret && memmem(ret, (size_t)(warn - ret), kLenderKey, sizeof(kLenderKey) - 1)) {
                // `return(0,Y.jsxs)(...)` has two sequential call parens: `(0,Y.jsxs)` then `(...)`.
                const uint8_t *p1 = find_matching_paren(buf, fsize, ret + 6);
                const uint8_t *p2 = (p1 && p1 + 1 < buf + fsize && p1[1] == '(')
                                        ? find_matching_paren(buf, fsize, p1 + 1)
                                        : NULL;
                if (p2 && p2 > warn) {
                    size_t len = (size_t)(p2 + 1 - ret);
                    if (len >= sizeof(kReturnNull) - 1 && len <= 2048) {
                        offs[found] = (size_t)(ret - buf);
                        lens[found] = len;
                        reps[found] = kReturnNull;
                        found++;
                    }
                }
            }
        }
    }
    free(buf);

    if (!found) {
        SX_DBG("Library sharing: no unpatched rows in steamui bundle (already hidden or bundle changed)");
        return;
    }

    FILE *f = fopen(path, "r+b");
    if (!f) {
        SX_WARN("Library sharing: could not open %s", path);
        return;
    }
    int patched = 0;
    for (int i = 0; i < found; i++) {
        char *rep = (char *)malloc(lens[i]);
        if (!rep)
            continue;
        memset(rep, ' ', lens[i]);
        memcpy(rep, reps[i], strlen(reps[i]));
        if (fseek(f, (long)offs[i], SEEK_SET) == 0 && fwrite(rep, 1, lens[i], f) == lens[i])
            patched++;
        else
            SX_WARN("Library sharing: write failed at offset %zu in %s", offs[i], path);
        free(rep);
    }
    if (fclose(f) != 0)
        SX_WARN("Library sharing: close failed for %s", path);
    if (patched)
        SX_LOG("Library sharing: hid %d UI row(s), preserving steamui bundle size", patched);
}
