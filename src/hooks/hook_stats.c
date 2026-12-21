// GetUserStats owner redirect
#include "hooks.h"
#include "../config/config.h"
#include "../feats/achievements.h"
#include "../feats/schema_owners.h"
#include "../constants.h"
#include "../steam_types.h"
#include "../util/log.h"
#include <stdint.h>

#define MSG_BODY_OFF          offsetof(CProtoBufMsg_t, body)
#define SEND_HASBITS_OFF      0x10
#define SEND_GAME_ID_OFF      0x18
#define SEND_STEAMID_OFF      0x28
#define SEND_STEAMID_HASBIT   8

#define RECV_ERESULT_OFF      0x5C
#define RECV_STATS_COUNT_OFF  0x20
#define RECV_ACH_COUNT_OFF    0x38

#define STORE_SEND_GAME_ID_OFF      0x30
#define STORE_SEND_CRC_OFF          0x48
#define STORE_RECV_FAILED_COUNT_OFF 0x20
#define STORE_RECV_CRC_OFF          0x38
#define STORE_RECV_OUT_OF_DATE_OFF  0x3C
#define STORE_RECV_ERESULT_OFF      0x40

typedef int (*fn_sendAndRecv)(void *self, void *send, uint32_t a2,
                              uint32_t timeOut, void *recv, uint32_t targetType);
static void *orig_sendAndRecv = NULL;

static inline uintptr_t msg_body(void *msg) {
    if (!msg) return 0;
    return *(uintptr_t *)((char *)msg + MSG_BODY_OFF);
}

static void send_set_owner(uintptr_t body, uint64_t owner) {
    *(uint64_t *)(body + SEND_STEAMID_OFF) = owner;
    *(uint32_t *)(body + SEND_HASBITS_OFF) |= SEND_STEAMID_HASBIT;
}

static void recv_keep_schema_only(uintptr_t body) {
    *(uint32_t *)(body + RECV_STATS_COUNT_OFF) = 0;
    *(uint32_t *)(body + RECV_ACH_COUNT_OFF)   = 0;
}

static int recv_is_ok(uintptr_t body) {
    return *(int32_t *)(body + RECV_ERESULT_OFF) == USERSTATS_RESP_ERESULT_OK;
}

static int try_owner(void *self, void *send, uint32_t a2, uint32_t timeOut,
                     void *recv, uintptr_t send_body, uintptr_t recv_body,
                     uint64_t owner) {
    fn_sendAndRecv orig = (fn_sendAndRecv)orig_sendAndRecv;
    send_set_owner(send_body, owner);
    int ret = orig(self, send, a2, timeOut, recv,
                   EMSG_CLIENT_GET_USER_STATS_RESPONSE);
    return ret && recv_is_ok(recv_body);
}

static int hook_sendAndRecv(void *self, void *send, uint32_t a2,
                            uint32_t timeOut, void *recv, uint32_t targetType) {
    fn_sendAndRecv orig = (fn_sendAndRecv)orig_sendAndRecv;

    if (sx_hook_passthrough("sendAndRecv"))
        return orig(self, send, a2, timeOut, recv, targetType);

    if (targetType == EMSG_CLIENT_STORE_USER_STATS_RESPONSE) {
        uintptr_t send_body = msg_body(send);
        uintptr_t recv_body = msg_body(recv);
        if (!send_body || !recv_body)
            return orig(self, send, a2, timeOut, recv, targetType);

        sx_config_t *cfg = sx_config_current;
        int appId = (int)(*(uint64_t *)(send_body + STORE_SEND_GAME_ID_OFF) & 0xFFFFFF);
        if (!cfg || !sx_config_has_app(cfg, appId))
            return orig(self, send, a2, timeOut, recv, targetType);

        int ret = orig(self, send, a2, timeOut, recv, targetType);
        int32_t eresult = *(int32_t *)(recv_body + STORE_RECV_ERESULT_OFF);
        if (ret && eresult == USERSTATS_RESP_ERESULT_OK) {
            SX_LOG("[stats] app %d: StoreUserStats accepted by server", appId);
            return ret;
        }

        uint32_t crc = *(uint32_t *)(send_body + STORE_SEND_CRC_OFF);
        *(int32_t *)(recv_body + STORE_RECV_ERESULT_OFF)      = USERSTATS_RESP_ERESULT_OK;
        *(uint8_t *)(recv_body + STORE_RECV_OUT_OF_DATE_OFF)  = 0;
        *(int32_t *)(recv_body + STORE_RECV_FAILED_COUNT_OFF) = 0;
        *(uint32_t *)(recv_body + STORE_RECV_CRC_OFF)         = crc;
        SX_LOG("[stats] app %d: StoreUserStats server eresult=%d (ret=%d); synthesized local OK (crc=0x%x)",
               appId, eresult, ret, crc);
        return 1;
    }

    if (targetType != EMSG_CLIENT_GET_USER_STATS_RESPONSE)
        return orig(self, send, a2, timeOut, recv, targetType);

    uintptr_t send_body = msg_body(send);
    uintptr_t recv_body = msg_body(recv);
    if (!send_body || !recv_body)
        return orig(self, send, a2, timeOut, recv, targetType);


    sx_config_t *cfg = sx_config_current;
    int appId = (int)(*(uint64_t *)(send_body + SEND_GAME_ID_OFF) & 0xFFFFFF);
    if (!cfg || !sx_config_has_app(cfg, appId))
        return orig(self, send, a2, timeOut, recv, targetType);

    // The exchange may download a schema. Give Steam a moment to persist it,
    // then fold it into the local achievement cache.
    if (sx_config_wants_achievements(cfg, appId))
        sx_ach_spoof_schedule(appId);

    uint64_t original = *(uint64_t *)(send_body + SEND_STEAMID_OFF);

    uint64_t pref = sx_schema_owners_preferred(appId);
    if (pref && try_owner(self, send, a2, timeOut, recv,
                          send_body, recv_body, pref)) {
        recv_keep_schema_only(recv_body);
        SX_DBG("[stats] app %d: schema via preferred owner %llu", appId,
               (unsigned long long)pref);
        return 1;
    }

    sx_owner_list_t reviewers;
    sx_schema_owners_get(appId, &reviewers);
    for (int i = 0; i < reviewers.count; i++) {
        uint64_t owner = reviewers.ids[i];
        if (owner == pref) continue;
        if (try_owner(self, send, a2, timeOut, recv,
                      send_body, recv_body, owner)) {
            recv_keep_schema_only(recv_body);
            sx_schema_owners_set_preferred(appId, owner);
            SX_LOG("[stats] app %d: schema via reviewer %llu", appId,
                   (unsigned long long)owner);
            return 1;
        }
        sx_schema_owners_blacklist(appId, owner);
    }

    *(uint64_t *)(send_body + SEND_STEAMID_OFF) = original;
    SX_DBG("[stats] app %d: no owner schema, passthrough", appId);
    return orig(self, send, a2, timeOut, recv, targetType);
}

#define JOB_STEAMID_OFF           0x188
#define JOB_GAMEID_OFF            0x190
#define JOB_LOCAL_STATS_OFF       0x1A0
#define LOCAL_STATS_CRC_OFF       0x10
#define WORKER_RESP_COUNT_SP_OFF  0x80
#define WORKER_RESP_CRC_SP_OFF    0xA0

typedef int (*fn_worker)(void *job);
static void *orig_worker = NULL;

static _Thread_local uintptr_t g_tl_worker_job = 0;
static _Thread_local uint64_t  g_tl_worker_orig_steamid = 0;

static int worker_appid(uintptr_t job) {
    uint32_t gid = *(uint32_t *)(job + JOB_GAMEID_OFF);
    return (int)(gid & 0xFFFFFFu);
}

static int run_worker_with_owner(void *job, uint64_t original, uint64_t owner) {
    fn_worker orig = (fn_worker)orig_worker;
    uintptr_t j = (uintptr_t)job;
    g_tl_worker_job = j;
    g_tl_worker_orig_steamid = original;
    *(uint64_t *)(j + JOB_STEAMID_OFF) = owner;
    int ret = orig(job);
    *(uint64_t *)(j + JOB_STEAMID_OFF) = original;
    g_tl_worker_job = 0;
    g_tl_worker_orig_steamid = 0;
    return ret;
}

static int hook_worker(void *job) {
    fn_worker orig = (fn_worker)orig_worker;
    uintptr_t j = (uintptr_t)job;
    sx_config_t *cfg = sx_config_current;
    if (!cfg || sx_hook_passthrough("RequestUserStats.worker"))
        return orig(job);

    int appId = worker_appid(j);
    if (!sx_config_has_app(cfg, appId))
        return orig(job);

    uint64_t original = *(uint64_t *)(j + JOB_STEAMID_OFF);

    uint64_t pref = sx_schema_owners_preferred(appId);
    if (pref) {
        int ret = run_worker_with_owner(job, original, pref);
        if (ret == USERSTATS_RESP_ERESULT_OK) {
            if (sx_config_wants_achievements(cfg, appId))
                sx_ach_spoof_schedule(appId);
            SX_LOG("[stats] app %d: unified schema via preferred owner %llu (ret=%d)",
                   appId, (unsigned long long)pref, ret);
            return ret;
        }
        sx_schema_owners_blacklist(appId, pref);
    }

    sx_owner_list_t reviewers;
    sx_schema_owners_get(appId, &reviewers);
    for (int i = 0; i < reviewers.count; i++) {
        uint64_t owner = reviewers.ids[i];
        if (owner == pref) continue;
        int ret = run_worker_with_owner(job, original, owner);
        if (ret == USERSTATS_RESP_ERESULT_OK) {
            sx_schema_owners_set_preferred(appId, owner);
            if (sx_config_wants_achievements(cfg, appId))
                sx_ach_spoof_schedule(appId);
            SX_LOG("[stats] app %d: unified schema via reviewer %llu (ret=%d)",
                   appId, (unsigned long long)owner, ret);
            return ret;
        }
        sx_schema_owners_blacklist(appId, owner);
    }

    SX_LOG("[stats] app %d: no owner schema in worker, passthrough", appId);
    return orig(job);
}

typedef struct { uint64_t _d0, sp, _d1; struct { uint64_t x[29]; } general; } sx_arm64_ctx_t;

static void instrument_worker_resp(void *address, void *ctx_) {
    (void)address;
    sx_arm64_ctx_t *ctx = (sx_arm64_ctx_t *)ctx_;
    uintptr_t job = (uintptr_t)ctx->general.x[19];
    if (!job) return;

    // Restore the user's real SteamID immediately after the network call so any
    // newly created CUserGameStats object belongs to the signed-in account.
    if (job == g_tl_worker_job && g_tl_worker_orig_steamid) {
        *(uint64_t *)(job + JOB_STEAMID_OFF) = g_tl_worker_orig_steamid;
    }

    sx_config_t *cfg = sx_config_current;
    if (!cfg || sx_hook_passthrough("RequestUserStats.worker")) return;
    int appId = worker_appid(job);
    if (!sx_config_has_app(cfg, appId)) return;

    // Only touch the response payload if Player.GetUserStats#1 succeeded.
    if ((ctx->general.x[0] & 1u) == 0) return;

    uint32_t *count = (uint32_t *)(ctx->sp + WORKER_RESP_COUNT_SP_OFF);
    uint32_t orig_count = *count;
    *count = 0;

    uintptr_t local_stats = *(uintptr_t *)(job + JOB_LOCAL_STATS_OFF);
    if (local_stats) {
        uint32_t local_crc = *(uint32_t *)(local_stats + LOCAL_STATS_CRC_OFF);
        *(uint32_t *)(ctx->sp + WORKER_RESP_CRC_SP_OFF) = local_crc;
    }
    SX_LOG("[stats] app %d: cleared %u owner stat(s) from reply (local_stats=%s)",
           appId, orig_count, local_stats ? "kept" : "new");
}

static sx_hook_def_t g_hooks[] = {
    {
        .name     = "sendAndRecv",
        .sig_name = "CAPIJob::sendAndRecv",
        .hook_fn  = (void *)hook_sendAndRecv,
        .orig_fn  = &orig_sendAndRecv,
        .optional = 1,
    },
    {
        .name     = "RequestUserStats.worker",
        .sig_name = "CAPIJobRequestUserStats::Run.worker",
        .hook_fn  = (void *)hook_worker,
        .orig_fn  = &orig_worker,
        .optional = 1,
    },
    {
        .name     = "RequestUserStats.worker.resp",
        .sig_name = "CAPIJobRequestUserStats::Run.worker.transport_ret",
        .hook_fn  = (void *)instrument_worker_resp,
        .orig_fn  = NULL,
        .optional = 1,
        .kind     = SX_HOOK_INSTRUMENT,
    },
};

int sx_hooks_stats_count(void) {
    return (int)(sizeof(g_hooks) / sizeof(g_hooks[0]));
}

sx_hook_def_t *sx_hooks_stats_defs(void) {
    return g_hooks;
}
