// Dynamic schema owner discovery via Steam Store reviews
// Based on the approach from SLSsteam by AceSLS (https://github.com/AceSLS/SLSsteam)
#include "schema_owners.h"
#include "../util/log.h"
#include <CoreFoundation/CoreFoundation.h>
#include <CFNetwork/CFNetwork.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

// The Store reviews JSON endpoint now redirects to the storefront for many
// networks. The community reviews page is HTML but exposes the same reviewer
// Steam IDs through profile links and data-miniprofile attributes.
#define REVIEWS_URL_FMT \
    "https://steamcommunity.com/app/%d/reviews/?browsefilter=%s&p=1"

#define REVIEWS_BUF_SIZE (256 * 1024)

#define STEAMID64_BASE 76561197960265728ULL

#define MAX_BLACKLIST     64

typedef struct {
    int      appId;
    uint64_t preferred;
    uint64_t blacklist[MAX_BLACKLIST];
    int      bl_count;
    time_t   cooldown_until;
} app_owner_state_t;

static pthread_mutex_t    g_states_mu = PTHREAD_MUTEX_INITIALIZER;
static app_owner_state_t *g_states = NULL;
static int                g_state_count = 0;
static int                g_state_cap = 0;

// Caller must hold g_states_mu.
static app_owner_state_t *find_or_create_locked(int appId) {
    for (int i = 0; i < g_state_count; i++)
        if (g_states[i].appId == appId) return &g_states[i];
    if (g_state_count >= g_state_cap) {
        int cap = g_state_cap ? g_state_cap * 2 : 64;
        app_owner_state_t *grown = (app_owner_state_t *)realloc(
            g_states, (size_t)cap * sizeof(*grown));
        if (!grown) return NULL;
        g_states = grown;
        g_state_cap = cap;
    }
    app_owner_state_t *s = &g_states[g_state_count++];
    memset(s, 0, sizeof(*s));
    s->appId = appId;
    return s;
}

static int is_blacklisted(app_owner_state_t *s, uint64_t owner) {
    for (int i = 0; i < s->bl_count; i++)
        if (s->blacklist[i] == owner) return 1;
    return 0;
}

static char *fetch_reviews_html(int appId, const char *filter) {
    char url_buf[256];
    snprintf(url_buf, sizeof(url_buf), REVIEWS_URL_FMT, appId, filter);

    CFURLRef url = CFURLCreateWithBytes(NULL, (const UInt8 *)url_buf,
                                        (CFIndex)strlen(url_buf),
                                        kCFStringEncodingUTF8, NULL);
    if (!url) return NULL;

    CFHTTPMessageRef req = CFHTTPMessageCreateRequest(NULL, CFSTR("GET"), url, kCFHTTPVersion1_1);
    CFRelease(url);
    if (!req) return NULL;

    CFHTTPMessageSetHeaderFieldValue(req, CFSTR("User-Agent"),
                                     CFSTR("Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) "
                                           "AppleWebKit/605.1.15 (KHTML, like Gecko) "
                                           "Version/17.0 Safari/605.1.15"));

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    CFReadStreamRef stream = CFReadStreamCreateForHTTPRequest(NULL, req);
#pragma clang diagnostic pop
    CFRelease(req);
    if (!stream) return NULL;

    CFReadStreamScheduleWithRunLoop(stream, CFRunLoopGetCurrent(),
                                    kCFRunLoopDefaultMode);

    if (!CFReadStreamOpen(stream)) {
        CFReadStreamUnscheduleFromRunLoop(stream, CFRunLoopGetCurrent(),
                                          kCFRunLoopDefaultMode);
        CFRelease(stream);
        return NULL;
    }

    char *buf = (char *)malloc(REVIEWS_BUF_SIZE);
    if (!buf) {
        CFReadStreamUnscheduleFromRunLoop(stream, CFRunLoopGetCurrent(),
                                          kCFRunLoopDefaultMode);
        CFReadStreamClose(stream);
        CFRelease(stream);
        return NULL;
    }

    CFAbsoluteTime deadline =
        CFAbsoluteTimeGetCurrent() + SCHEMA_OWNERS_FETCH_TIMEOUT_SEC;

    CFIndex total = 0;
    int timed_out = 0;
    while (total < (CFIndex)(REVIEWS_BUF_SIZE - 1)) {
        CFStreamStatus st = CFReadStreamGetStatus(stream);
        if (st == kCFStreamStatusAtEnd || st == kCFStreamStatusError)
            break;

        if (CFReadStreamHasBytesAvailable(stream)) {
            CFIndex n = CFReadStreamRead(stream, (UInt8 *)buf + total,
                                         (CFIndex)(REVIEWS_BUF_SIZE - 1) - total);
            if (n <= 0) break;
            total += n;
            continue;
        }

        CFTimeInterval remaining = deadline - CFAbsoluteTimeGetCurrent();
        if (remaining <= 0) { timed_out = 1; break; }

        CFTimeInterval slice = remaining < 0.25 ? remaining : 0.25;
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, slice, true);
    }

    CFReadStreamUnscheduleFromRunLoop(stream, CFRunLoopGetCurrent(),
                                      kCFRunLoopDefaultMode);
    CFReadStreamClose(stream);
    CFRelease(stream);

    if (timed_out) {
        SX_WARN("[schema_owners] app %d: reviews fetch timed out after %.0fs",
                appId, (double)SCHEMA_OWNERS_FETCH_TIMEOUT_SEC);
        free(buf);
        return NULL;
    }

    if (total <= 0) { free(buf); return NULL; }
    buf[total] = '\0';
    return buf;
}

static int add_owner(uint64_t id, uint64_t *out, int count, int max,
                     app_owner_state_t *state) {
    if (count >= max || id < STEAMID64_BASE) return 0;
    if (state && is_blacklisted(state, id)) return 0;
    for (int i = 0; i < count; i++)
        if (out[i] == id) return 0;
    out[count] = id;
    return 1;
}

// Pull numeric reviewer profile IDs out of the community reviews HTML.
static int extract_steamids_into(const char *html, uint64_t *out, int count,
                                 int max, app_owner_state_t *state) {
    if (!html || !out || max <= 0 || count >= max) return count;

    const char *needle = "steamcommunity.com/profiles/";
    const char *p = html;
    while (count < max && (p = strstr(p, needle)) != NULL) {
        p += strlen(needle);
        char *end = NULL;
        unsigned long long id = strtoull(p, &end, 10);
        if (end == p || id == 0) { p = end ? end : p + 1; continue; }
        p = end;
        if (add_owner((uint64_t)id, out, count, max, state)) count++;
    }

    // Reviews whose author uses a vanity URL still carry the numeric account id.
    const char *miniprofile = "data-miniprofile=\"";
    p = html;
    while (count < max && (p = strstr(p, miniprofile)) != NULL) {
        p += strlen(miniprofile);
        char *end = NULL;
        unsigned long long account = strtoull(p, &end, 10);
        if (end == p || account == 0 || account > 0xFFFFFFFFull) {
            p = end ? end : p + 1;
            continue;
        }
        p = end;
        if (add_owner(STEAMID64_BASE + account, out, count, max, state)) count++;
    }
    return count;
}

__attribute__((unused))
static int extract_steamids(const char *html, uint64_t *out, int max,
                            app_owner_state_t *state) {
    return extract_steamids_into(html, out, 0, max, state);
}

void sx_schema_owners_get(int appId, sx_owner_list_t *out) {
    out->count = 0;
    if (appId <= 0) return;

    time_t now = time(NULL);
    pthread_mutex_lock(&g_states_mu);
    app_owner_state_t *s = find_or_create_locked(appId);
    if (!s) {
        pthread_mutex_unlock(&g_states_mu);
        return;
    }
    if (s->cooldown_until > now) {
        int rem = (int)(s->cooldown_until - now);
        pthread_mutex_unlock(&g_states_mu);
        SX_DBG("[schema_owners] app %d: on cooldown for %d more seconds",
               appId, rem);
        return;
    }
    pthread_mutex_unlock(&g_states_mu);

    // Try top-rated reviewers first (older accounts are far more likely to have
    // public game details), then supplement with most-recent reviewers up to
    // SCHEMA_OWNERS_MAX.
    static const char *const filters[] = { "toprated", "mostrecent" };
    int any_ok = 0;
    for (int i = 0; i < 2 && out->count < SCHEMA_OWNERS_MAX; i++) {
        char *html = fetch_reviews_html(appId, filters[i]);
        if (!html) continue;
        any_ok = 1;
        pthread_mutex_lock(&g_states_mu);
        s = find_or_create_locked(appId);
        out->count = extract_steamids_into(html, out->ids, out->count,
                                           SCHEMA_OWNERS_MAX, s);
        pthread_mutex_unlock(&g_states_mu);
        free(html);
    }

    pthread_mutex_lock(&g_states_mu);
    s = find_or_create_locked(appId);
    if (!any_ok) {
        if (s) s->cooldown_until = now + SCHEMA_OWNERS_COOLDOWN_MINUTES * 60;
        pthread_mutex_unlock(&g_states_mu);
        SX_WARN("[schema_owners] app %d: reviews page request failed", appId);
        return;
    }

    if (out->count == 0 && s)
        s->cooldown_until = now + SCHEMA_OWNERS_COOLDOWN_MINUTES * 60;
    pthread_mutex_unlock(&g_states_mu);

    SX_DBG("[schema_owners] app %d: found %d reviewer(s)", appId, out->count);
}

void sx_schema_owners_blacklist(int appId, uint64_t owner) {
    pthread_mutex_lock(&g_states_mu);
    app_owner_state_t *s = find_or_create_locked(appId);
    if (!s || is_blacklisted(s, owner) || s->bl_count >= MAX_BLACKLIST) {
        pthread_mutex_unlock(&g_states_mu);
        return;
    }
    s->blacklist[s->bl_count++] = owner;
    if (s->preferred == owner) s->preferred = 0;
    pthread_mutex_unlock(&g_states_mu);
    SX_DBG("[schema_owners] app %d: blacklisted owner %llu", appId,
           (unsigned long long)owner);
}

void sx_schema_owners_set_preferred(int appId, uint64_t owner) {
    pthread_mutex_lock(&g_states_mu);
    app_owner_state_t *s = find_or_create_locked(appId);
    if (s) s->preferred = owner;
    pthread_mutex_unlock(&g_states_mu);
}

uint64_t sx_schema_owners_preferred(int appId) {
    pthread_mutex_lock(&g_states_mu);
    app_owner_state_t *s = find_or_create_locked(appId);
    uint64_t pref = s ? s->preferred : 0;
    pthread_mutex_unlock(&g_states_mu);
    return pref;
}
