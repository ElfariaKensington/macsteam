import XCTest
@testable import MacsteamApp

@MainActor
final class SteamUIWebPatchTests: XCTestCase {
    func testBundledWebPatchScriptExistsAndLoads() throws {
        let url = try XCTUnwrap(SteamUIWebPatchBridge.bundledScriptURL(),
                                "steamui-patches.js must be bundled with MacsteamApp")
        let content = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(content.contains("__macsteamWebPatches"))
        XCTAssertTrue(content.contains("IgnoreCloud"))
        XCTAssertTrue(content.contains("IgnorePendingCloudSessions"))
        XCTAssertTrue(content.contains("#AppDetails_InSharedLibrary"))
    }

    func testSyncExpressionEmbedsToggleState() {
        let on = SteamUIWebPatchBridge.syncExpression(
            script: "window.__macsteamWebPatches = { __version: 1, configure: () => ({ status: 'installed' }) };",
            hideWhatsNew: true,
            hideCloudErrors: true
        )
        XCTAssertTrue(on.contains("hideWhatsNew: true"))
        XCTAssertTrue(on.contains("hideCloudErrors: true"))

        let off = SteamUIWebPatchBridge.syncExpression(
            script: "/* stub */",
            hideWhatsNew: false,
            hideCloudErrors: false
        )
        XCTAssertTrue(off.contains("hideWhatsNew: false"))
        XCTAssertTrue(off.contains("hideCloudErrors: false"))
    }

    func testConfigStoreTriggersLiveSyncOnMutationsAndSkipsNoOps() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macsteam-config-sync-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        var events: [(MacsteamConfig, MacsteamConfig)] = []
        let store = ConfigStore(
            configFile: dir.appendingPathComponent("config.yaml"),
            backupDir: dir.appendingPathComponent("backups"),
            autoSyncSteam: false,
            onConfigSaved: { prev, curr in events.append((prev, curr)) }
        )
        store.load()

        // Addition triggers callback
        try store.mutate { _ = $0.addApp(570) }
        XCTAssertEqual(events.count, 1)
        XCTAssertEqual(SteamLibraryActivation.probeAppID(previous: events[0].0, current: events[0].1), 570)

        // No-op mutation does not trigger callback
        try store.mutate { _ = $0.addApp(570) }
        XCTAssertEqual(events.count, 1)

        // Removal triggers callback and probes the removed appID
        try store.removeApps([570])
        XCTAssertEqual(events.count, 2)
        XCTAssertEqual(SteamLibraryActivation.probeAppID(previous: events[1].0, current: events[1].1), 570)

        // Empty-to-empty toggle falls back to 480
        try store.setHideWhatsNew(true)
        XCTAssertEqual(events.count, 3)
        XCTAssertEqual(SteamLibraryActivation.probeAppID(previous: events[2].0, current: events[2].1), 480)
    }
}
