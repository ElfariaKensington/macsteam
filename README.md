# macsteam 

"Steam unlock client" for macOS. ARM macOS, specifically. **This does not support Intel Macs!**

## Huh?

If you don't know what a Steam Unlock Client is, think 'SteamTools/OpenSteamTool/HubcapTools'. SLSSteam if you have good taste. If you don't know what those are, this isn't for you.

This is a minimal unlock client, at the moment. It supports game ownership spoofing ('unlocking') and license injection/downloading. It also has an achievement schema fetcher that is, umm, heavily 'inspired' by the one used in [SLSSteam](https://github.com/AceSLS/SLSsteam) but is no where as good or as well tested as that component was re-engineered hastily over the course of a few hours so that I could release.... 

There is also achievement spoofing: right-click a game in the Apps list and choose Achievements… to pick every achievement or just the ones you want. The same picker is available from the Achievements item in a game's Steam Properties sidebar. macSteam marks them as unlocked in Steam's local stats cache, so the game and the Steam library show them as earned. For games you own, tick “Upload to Steam profile” to store the selection on your Steam account as well; games you do not own stay local. Clearing a game's selection keeps previous unlocks and progress recorded during play. If a previously selected achievement is earned again, the cache needs a distinct game-provided unlock time to distinguish it from a stale manual entry.

Steam handles gameplay stats requests and in-game notifications directly. The library display refreshes from local progress when Steam saves it. A library refresh cannot create an in-game popup or recover an event the game never recorded.

Other than that one thing, this is an original work. It is _not_ a port of OpenSteamTool or SLSSteam to macOS. 

Manifest request codes are fetched from ManifestDeX over HTTPS, using the provider protocol documented in [OpenSteamTool PR #200](https://github.com/OpenSteam001/OpenSteamTool/pull/200). Downloads depend on this external service being available.

## How?

1. The config app deploys a dylib 'into' the Steam app bundle. 
2. A dylib (`macsteam.dylib`) is injected into Steam on launch, which does the unlock work.

Pretty boring. 

macsteam also hides the "From the library of…" row (including the lender
avatar/status) and the legacy library-sharing retirement notice. It only changes
the UI; sharing permissions are unaffected.

All Steam UI changes (these rows, the What's New shelf, the Cloud error option
below, Store cards, and the Properties Achievements tab) run at runtime inside
Steam's live CEF context over CDP (`steamui-patches.js`, `hubcap-store.js`,
`properties.js`). Steam's `steamui/` files are never modified on disk or parsed
from minified JS/CSS bundles, so Steam client updates and bundler changes cannot
break them. On first launch after upgrading, macsteam restores any files older
versions edited on disk and deletes their `sp.js.macsteam-cloud.*` recovery copies.

## macSteam Config

The companion app can handle all the basics. It can deploy the macSteam dylib, it can import games, you can use it to remove games from your unlock list, you can toggle the features that support being toggled (with more to come). You can also edit the config by hand by going to ```~/Library/Application Support/macSteam``` and editing the config file.

In macSteam Settings, **Hide Steam Cloud errors** optionally hides library Cloud
error indicators and Cloud failure/conflict notifications without disabling syncing.
Error-only Cloud columns collapse completely, and sidebar titles retain their
normal installed/uninstalled colors. It continues past game-launch Cloud warnings
using Steam’s “play anyway” action, without choosing local or remote saves. It defaults to off. Restart Steam
after changing it; turning it off shows the original UI again. The config key is
`HideCloudErrors: yes` (or `no`).

The Cloud patch hooks Steam's live runtime stores, notification tray/toast filter,
`SteamClient.Apps` game-action requests, and localized DOM labels; it never parses
minified bundles or CSS hashes, and toggling settings applies live without
restarting Steam.

Regression check against Valve's current bundle (also run by `steam_compat.py` in CI):
```bash
python3 scripts/tests/steamui_patches.py                 # downloads the live bundle
python3 scripts/tests/steamui_patches.py /path/to/steamui
```

## Usage

Download the latest release from the [Releases page](https://github.com/crghofficial/macsteam/releases).

Unzip it. Move macSteam Config to Applications. 

Open the **Steam** page. The installation button says **Update** for an older Steam
client and **Downgrade** for a newer one. Both install the same Valve build
selected for the bundled signatures. **Restore** appears when the build or
installation record cannot be verified. If the build already matches, use
**Install**, **Update** or **Reinstall** to deploy the integration.

Installation blocks automatic Steam client updates on launch, including
security fixes. **Allow Updates** turns them back on. If Steam starts with an
unrecognized build or without a matching signature profile, macSteam stays
inactive and shows a macOS alert. Quit Steam, open macSteam Config and follow
the action on the **Steam** page. If verification keeps failing, opt out of the
Steam beta and use **Repair** before installing again.

When adding a new target build, update the signed Valve manifest, version and
uncompressed client SHA-256 in `PinnedManifest.swift` together with the matching
profile under `signatures/macos.arm64`. Run `make test` before packaging.

## Building from source

The dylib:

```bash
make rebuild
```

The config app:

```bash
cd macsteam-app
bash make_app.sh
```

LuaTools Discord sign-in and daily usage use the public anonymous client key
in `macsteam-app/.luatools-anon-key`. The build bundles it before signing so
Finder launches need no environment setup. To override the default, set
`LUATOOLS_ANON_KEY` at build time. GitHub Actions uses the repository secret
of the same name when set. Never use a user token or service key here.

There is also a science experiment in the repo, a macSteam launcher that does not modify the Steam app bundle in any way. It is included for the enjoyment of others, but is not intended to be used. 

## OnlineFix

OnlineFix routing from [SomeAppOnlineFix](https://github.com/ElfariaKensington/SomeAppOnlineFix)
(AGPL-3.0) runs inside `macsteam.dylib`. In the config app, right-click a game in
Apps and choose **OnlineFix…** to enable routing and select compatibility patches.
Settings are read again on each launch, so changing them does not require restarting Steam.
A valid original game license is still required. This routing does not itself grant ownership.

Alternatively, add `-onlinefix` to a game's launch options; `-realappid` keeps its
original AppID visible after networking starts. Without either per-game configuration
or `-onlinefix`, macsteam leaves the game's OnlineFix identity alone.

The existing `config.yaml` stores per-game options separately from the unlock list:

```yaml
OnlineFix:
  105600:
    KeepRealAppID: no
    StartupAppID: yes
    OverlayAppID: yes
    InputAppID: yes
    StatsAppID: yes
```

The session uses AppID 480 for networking, while the optional patches restore the
original startup, overlay, controller and stats identities. All four patches default
to enabled. Only one routed game per Steam process is supported. The seven required
hooks must all resolve and install before routing activates. Profiles are included
for Steam builds 1791918634 and 1792618285; older profiles leave routing inactive.
`MACSTEAM_DISABLE=onlinefix` disables installation. No separate OnlineFix manager or
dylib is required. Game-file and Wine/Photon patches from the source manager are not
part of the Steam routing runtime.

Run `make test-onlinefix` for the runtime and C/Swift config integration checks.

## Contributing

PRs are welcome. I could currently badly use a **real name** and an **icon**.

## License

AGPLV2 with grifters being the reason why.
