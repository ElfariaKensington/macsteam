// Adapted from ElfariaKensington/SomeAppOnlineFix (AGPL-3.0).
#pragma once
#include <stdbool.h>
#include <stdint.h>
#include <stdatomic.h>
#include "patch/patch.h"

typedef struct {
    uint32_t game;
    bool keep_id, networking;
    // The game has asked for its AppID this launch. Networking only counts after this:
    // Steam itself touches the networking IPC within ~1s of every spawn, before the game
    // process exists, which would otherwise end the real-AppID startup window at once.
    bool identity_seen;
    uint32_t early_networking;
    uint64_t generation;
    OFPatches patches;
} OFSession;

bool of_argument(const char *command, const char *argument);
bool of_config_game(uint32_t game, bool *keep_id, OFPatches *patches);
void of_start(const char *command, const uint64_t *game);
OFSession of_session(void);
void of_networking(void);
void of_identity_queried(uint32_t method);
bool of_is_get_appid(uint32_t method);
uint32_t of_identity(OFSession session, uint32_t reported);
void of_patch_environment(OFSession session, uint64_t *game, uint64_t *overlay);
uint32_t of_patch_input(OFSession session, uint32_t reported);
bool of_patch_stats(OFSession session, int kind, const void *payload, int size, unsigned char output[20]);
void of_log(const char *format, ...);


extern _Atomic bool of_ready;
