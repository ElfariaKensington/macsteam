# macSteam Glass preview

Based on macsteam 0867e89, with the local LiquidGlassCPP Metal renderer, shader and required headers from d004a968f74e767a98350c8335e6cae8832aa611. This is a side-by-side build for evaluating the interface. It shares the on-disk library, has its own preferences, skips helper registration, and omits the deployment payload, client configuration, updater registration and custom URL scheme. The existing production application stays in place.

## Components

- GlassChrome/Chrome.mm connects the C interface to the library. It renders traffic lights, sidebar, toolbar, hero actions and individual controls. The Prism optics use the demo's Prismatic Crystal values with control-specific dispersion and refraction. Controls keep the original bevel and rim, without extra button shadows. The sidebar and menu surfaces retain their separate material settings. The toolbar fades from 26% white through 14% to transparent over 104 points. Contrast.hpp samples local luminance independently for toolbar glyphs and labels, with hysteresis to avoid flicker. The hint is drawn by LiquidGlassCPP and the active editor uses the same foreground choice.
- GlassChrome/lg/renderer_metal.mm compiles the shader from shaders.inc. The embedded parent pass renders the refraction texture off screen and the transparent Metal layer presents the result. A reusable bitmap feeds Image.update directly. Unchanged popup frames and parent blur can be reused, and blur work is bounded by the library's sampling regions. The embedded headers preserve clear material on focus loss and respect the disabled focus ring setting.
- GlassChrome/Navigation.hpp routes sidebar input through the library's hit testing, springs and draggable selection. Segment.hpp uses SegmentedControl, drawToolbarSegmented and the library's lift spring. Both groups commit on release.
- Sources/MacsteamApp/AppDelegate.swift and MainViewController.swift keep the AppKit window, hide standard traffic lights, mask the content to 36-point continuous corners and resize the full-width gallery. SidebarViewController.swift forwards input, tracks the native field editor and updates the texture using the underlying application view. LibraryGallery.swift manages the single full-width banner and artwork dissolve.
- DesignSystem.swift hosts the Metal control layers, click targets and in-window panels. The picker uses PopUpButton for interaction and the demo's drawPopUpButton and drawGlassMenu for painting. Its menu fades on a separate layer. Gallery actions use ContextMenu. Native editing, scrolling, keyboard routing, sheets and system dialogs remain in AppKit.

## Reproduce

Run these commands from macsteam-app on macOS with Xcode and Metal available. Select an unused output path for the preview.

```sh
swift test
swift test -c release -Xlinker -platform_version -Xlinker macos -Xlinker 13.0 -Xlinker "$(xcrun --sdk macosx --show-sdk-version)"
clang++ -std=c++20 -IGlassChrome/lg GlassChrome/Tests/glass_navigation.cpp -o .build/glass-navigation
.build/glass-navigation
./make_glass_preview.sh
```

The preview is locally signed. Quit it to return to the installed application. The preview can modify real library data if you use editing actions.

## Rendering and window placement

The sidebar radius is 30 points. Gallery actions use a transparent nonactivating child panel. Its LiquidGlassCPP content is placed next to the cover in screen coordinates, preferring the right side and flipping at the display edge. App content can supply refraction within the main window. The renderer does not capture other apps or desktop pixels beyond the parent window.

Safarium changes ce3561c and e4f7534 informed frame reuse and display scheduling. On macOS 14 and later a view display link coalesces pending chrome work and pauses while idle. On macOS 13 the dispatch fallback remains. The gallery keeps recent decoded covers (48 MiB cost limit). When the banner and heading have left the viewport, only poster layers intersecting the sampled toolbar strip need compositing, followed by the original gradient. The strip uses a separate 16 MiB cost limit for poster snapshots. Hovered and loading tiles bypass snapshot reuse. The full hierarchy path remains available for the banner, transitions and other views.

## Local verification

Packaged Release executable SHA-256 `f9721b3687afee3b9621fb06a013c8a98259aa52cf9d3672887b020c58597bf3`. Launched the side-by-side bundle on macOS 27.3 arm64. Verified deep strict signature and LC_BUILD_VERSION minimum 13.0, SDK 27.2. Sequoia hardware was not tested. Release source tests passed (51), as did standalone C++ input and contrast tests. On the packaged executable, checked a rightmost cover at the top and after scrolling (Grounded), placement beyond the parent, Escape dismissal, drag to Store and return to Installed.

Synthetic scroll, 1140 by 734 points at 2x, after 60 initial events. Three trials of 60 down and 60 up events, 270 pixel request, 15 ms sleep between posts plus window checks and 850 ms settling time. Process CPU seconds before poster strip reuse were 2.69, 3.07, 2.98. Final bundle measured 2.47, 2.49, 2.44. This is a local workload comparison, not frame rate or a guarantee of identical scrolling distance. Event coalescing, artwork arrival and system load vary.
