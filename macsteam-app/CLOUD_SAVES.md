# Cloud Saves in macSteam Config

Open **Cloud Saves** under Library in macSteam Config. The controls use macSteam’s AppKit layout, GlassChrome sidebar, pickers, switches, search fields and buttons. The controller loads only when selected. Opening Config does not install the Steam runtime, enumerate saves, launch a browser or test accounts.

## Navigation

* **Cloud Saves** is a single top-level item in the sidebar with no nested child pages. Its toolbar switcher moves between **Overview**, **Saves**, and **Settings**. Up and down arrows step directly across the four sidebar destinations (**Apps**, **Cloud Saves**, **Steam**, **Settings**).
* **Overview** shows a quiet status strip when CloudRedirect is installed and up to date, and only displays an **Install…**, **Update…**, or **Repair…** banner when Steam integration is missing, damaged, or has an actual runtime change. Account sign-in, connection tests, and object storage credentials appear directly inline under **Storage** without a nested manage step.
* **Saves** unifies saved games, local backups, Steam Community files, and unreferenced file scans in one view. **Back Up** saves a copy and updates the **Local backups** section immediately below. **Files…** opens a sheet for the chosen game while keeping search and pagination in place.
* **Transfer…** in Overview opens the transfer sheet directly. The main action changes from **Scan** to **Copy…** once the scan finds data. **Done** and Escape dismiss an idle sheet; use **Cancel** explicitly to stop a transfer.
* **Settings** unifies managed app IDs, notifications, game activity sync, Lua scripts, manifest pins, and (when installed) the **Remove…** action for CloudRedirect. Unsaved additional IDs stay preserved while switching tabs.

## Operation

CloudRedirect and macSteam Config share the existing CloudRedirect configuration, backup directories and Keychain helper. Keep one settings editor open at a time. A change to the Steam account or settings file requires a refresh before saving or restoring. A broken configuration is left untouched.

* Select **Save location** to choose this Mac, a folder, Google Drive, OneDrive, Cloudflare R2 or S3. Selecting a new location leaves previous data in place. Select **Manage** below the picker to check the connection.
* Enable **Redirect cloud saves** and use **Sync Settings** for additional game IDs, notifications, activity and scripts. The Steam runtime applies settings when Steam starts.
* Quit Steam before installing, updating, repairing or removing the runtime. The install action checks compatibility and requests confirmation if support cannot be verified. Removing the runtime preserves local files, backups and provider settings.
* **Game Saves** reads local inventory first. A provider failure leaves local saves available. Use the actions beside a game to back up local files and Steam userdata or inspect cloud files. Close the game before backing up. Quit Steam before restoring or deleting data. Local backups cannot recover cloud-only files.
* The transfer tool copies all accounts on the selected source. Configure each provider first. Cancellation leaves completed copies in place. The active provider changes only after a completed transfer with zero reported failures.

## Steam startup

During the first 30 seconds, a new, complete Steam cloud log entry for an evaluation can use the fast inventory path. A launch, a pending write or an ambiguous entry does not count as evidence of a completed inventory. A partial record cannot be reused for a game that already received a full query. A deferred response preserves the client's change number so the next normal request can get the real manifest.

Two workers handle speculative reads, leaving slots available for game launches. A burst shares a 4 ms wait for a fast response. After that, uncached lookups continue in the background. This allowance can renew after a second. The queue is limited to 32 pending lookups and they expire after 30 seconds. Work beyond these limits is deferred until a normal request. A launch can promote a pending lookup or join an existing read. The wait allowance only limits the time intentionally spent waiting for the provider. It does not limit OS scheduling or local filesystem latency.

## Component map

| Path | Responsibility |
| --- | --- |
| GlassChrome/Navigation.hpp and Chrome.mm | Sidebar disclosure, selection and press or drag interaction |
| Sources/MacsteamApp/SidebarViewController.swift | Pointer, accessibility and keyboard routing |
| Sources/MacsteamApp/MainViewController.swift | Lazy controller and shared detail host |
| Sources/MacsteamApp/CloudSaves/CloudNavigation.swift | Peer sections and the attached transfer and file sheets |
| Sources/MacsteamApp/CloudSaves | Settings, library, backups, transfers and provider controls |
| vendor/CloudRedirect/ui-macos/Package.swift | CloudRedirectKit and CloudRedirectSupport libraries |
| vendor/CloudRedirect/ui-macos/Services | Shared persistence, asynchronous operations, provider and backup services |
| stage_cloud.sh | Signed runtime payload and third-party notices |
| Tests/MacsteamAppTests/CloudSavesTests.swift | Isolated AppKit interaction tests and optional preview capture |
| vendor/CloudRedirect/src/platform/macos/launch_preparation.cpp | Fresh startup evaluation records and actual game launch events |
| vendor/CloudRedirect/src/common/app_state.cpp and rpc_handlers.cpp | Bounded reads, pending writes, change numbers, cache and manifest responses |
| vendor/CloudRedirect/src/common/appinfo_cache.cpp | Local game metadata and file mapping rules |
| vendor/CloudRedirect/src/platform/macos/stats_account_sync.cpp | Per-account state and retry handling |
| vendor/CloudRedirect/tests/macos_startup_tests.cpp and macos_startup_benchmark.cpp | Startup correctness checks and synthetic timing |

## Local build

The CloudRedirect runtime, Swift services and tests are part of macSteam under vendor/CloudRedirect. The game library and cloud runtime share the same pinned Dobby sources. Use an Apple silicon Mac with Xcode and CMake. The macSteam UI keeps its macOS 13 minimum. The cloud runtime requires macOS 15 or later. Run these commands from the repository root.

~~~sh
make
swift test -c release --package-path vendor/CloudRedirect/ui-macos
cd macsteam-app
swift test -c release --filter 'CloudSavesTests|testPicker|testStorePicker|testGalleryPlacement'
clang++ -std=c++20 -I.build/checkouts/LiquidGlassCPP/src GlassChrome/Tests/glass_navigation.cpp -o .build/glass-navigation
.build/glass-navigation
bash make_app.sh
codesign --verify --deep --strict "macSteam Config.app"
~~~

The packaging script builds the native tools in out/cloudredirect and preserves the LuaTools client registration. It verifies two pinned upstream source files to package the same Google Drive and OneDrive desktop registrations for Config and the runtime. To supply an offline copy of these files, set CLOUDREDIRECT_UPSTREAM_SOURCE as described in [the attribution notes](../vendor/CloudRedirect/UPSTREAM.md). No network requests for these files occur when launching the app.

CLOUDREDIRECT_SOURCE can point to a copy of the bundled sources with the same sibling dobby directory. Set CLOUDREDIRECT_BUILD only to reuse binaries and CloudClients.plist generated together from that source.

The packaged app carries its own runtime files in Contents/Resources/runtime. It does not require a separate CloudRedirect app or either source checkout at run time. The test preview is optional. Set MACSTEAM_PREVIEW_OUTPUT to a dedicated output directory on macOS 26 or later to capture only the synthetic fixture window. Set MACSTEAM_PREVIEW_ICON and MACSTEAM_PREVIEW_VERSION to use the matching macSteam icon and version in previews.

## Reproducing the inventory measurement

After packaging, build the optional target from macsteam-app and run it in an isolated temporary directory. The first argument is the simulated per-read delay in milliseconds. A second argument waits for the queued reads to finish and checks the result. The program times seven changelist responses in one process. The repeat request must see change number 45 and the mock provider must receive zero writes. It does not launch Steam or use a live provider.

~~~sh
export CLOUDREDIRECT_BUILD="${CLOUDREDIRECT_BUILD:-$PWD/../out/cloudredirect}"
cmake --build "$CLOUDREDIRECT_BUILD" --target macos_startup_benchmark
for delay in 0 3 12 25 50 100 200 1800
do
    "$CLOUDREDIRECT_BUILD/macos_startup_benchmark" "$delay"
done
"$CLOUDREDIRECT_BUILD/macos_startup_benchmark" 1800 drain
~~~
