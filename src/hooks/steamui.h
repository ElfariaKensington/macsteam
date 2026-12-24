#ifndef SX_HOOKS_STEAMUI_H
#define SX_HOOKS_STEAMUI_H

// One-time cleanup of legacy on-disk Steam UI edits (steam_osx only).
// Active Steam UI web patches run at runtime via the CDP bridge (steamui-patches.js).
void sx_steamui_restore_disk(void);

#endif
