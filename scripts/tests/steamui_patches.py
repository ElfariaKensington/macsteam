#!/usr/bin/env python3
"""Regression check for the runtime CDP Steam UI web patches against Valve's shipped steamui.

    python3 scripts/tests/steamui_patches.py                # downloads the live Steam bundle
    python3 scripts/tests/steamui_patches.py /path/to/steamui

Steam UI web patches run in SharedJSContext via CDP (steamui-patches.js) rather than
patching steamui/ files on disk or interposing open() in Steam Helper. This checks:
  1. steamui-patches.js parses and passes all unit/DOM/store/IPC behavior tests in Node;
  2. Valve's live steamui bundle still exposes the stable runtime contracts we rely on
     (LocalizationManager keys, SteamClient.Apps.ContinueGameAction / IgnoreCloud /
     IgnorePendingCloudSessions, NotificationStore Cloud types 15 & 16, and display_status).
"""
from pathlib import Path
import shutil
import subprocess
import sys

repo = Path(__file__).resolve().parents[2]
here = Path(__file__).resolve().parent
sys.path.insert(0, str(here))

if len(sys.argv) > 1:
    steamui = Path(sys.argv[1])
else:
    import steam_bundle
    print('Steam client build', steam_bundle.build())
    steamui = Path(steam_bundle.steamui())

failures = []


def check(ok, message):
    print(('ok   ' if ok else 'FAIL ') + message, flush=True)
    if not ok:
        failures.append(message)


script = repo / 'macsteam-app/Sources/MacsteamApp/Resources/steamui-patches.js'
check(script.is_file(), 'steamui-patches.js exists')

node = shutil.which('node')
check(bool(node), 'node is available')
if node and script.is_file():
    syntax = subprocess.run([node, '--check', str(script)], capture_output=True, text=True)
    check(syntax.returncode == 0, 'steamui-patches.js syntax valid' + (': ' + syntax.stderr.strip() if syntax.returncode else ''))
    unit = subprocess.run([node, str(here / 'steamui_web_patches.cjs')], cwd=repo, capture_output=True, text=True)
    check(unit.returncode == 0, 'steamui_web_patches.cjs unit suite passes' + (': ' + unit.stderr.strip() if unit.returncode else ''))

# Check stable runtime contracts across all shipped steamui JS bundles (no chunk filename assumptions).
js_blobs = []
for p in sorted(steamui.glob('*.js')):
    try:
        js_blobs.append(p.read_text(errors='ignore'))
    except OSError:
        pass
combined = '\n'.join(js_blobs)
check(len(js_blobs) > 0, f'loaded {len(js_blobs)} steamui JS file(s)')

CONTRACTS = [
    ('#AppDetails_InSharedLibrary', 'localization key #AppDetails_InSharedLibrary'),
    ('#FamilyGroup_OldSharingWarning', 'localization key #FamilyGroup_OldSharingWarning'),
    ('#LibraryHome_NewUpdates', 'localization key #LibraryHome_NewUpdates'),
    ('#AppDetails_SectionTitle_CloudStatus', 'localization key #AppDetails_SectionTitle_CloudStatus'),
    ('#AppProperties_SteamCloudSection', 'localization key #AppProperties_SteamCloudSection'),
    ('RegisterForGameActionUserRequest', 'SteamClient.Apps.RegisterForGameActionUserRequest IPC'),
    ('ContinueGameAction', 'SteamClient.Apps.ContinueGameAction IPC'),
    ('IgnoreCloud', 'IgnoreCloud launch continuation action'),
    ('IgnorePendingCloudSessions', 'IgnorePendingCloudSessions launch continuation action'),
    ('Cloud Sync Failure', 'Cloud Sync Failure notification record'),
    ('Cloud Sync Conflict', 'Cloud Sync Conflict notification record'),
    ('display_status', 'CAppOverview.display_status property'),
]
for needle, label in CONTRACTS:
    check(needle in combined, f'Steam runtime contract present: {label}')

if failures:
    print('\nFAILED (%d): %s' % (len(failures), '; '.join(failures)), file=sys.stderr)
    sys.exit(1)
print('\nSteam UI patches OK')
