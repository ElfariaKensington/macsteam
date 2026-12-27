#pragma once

#include "../resolver/sigdb.h"

// Use the package directory next to the client that was actually loaded.
uint64_t sx_steam_build(const char *client_path);
int sx_steam_profile(uint64_t build, sx_sigdb_t *out);
