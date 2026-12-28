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

    func testBKVSerializeAndClearLocalUnlocks() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macsteam-ach-clear-\(UUID().uuidString)", isDirectory: true)
        let statsDir = dir.appendingPathComponent("appcache/stats", isDirectory: true)
        let userdata = dir.appendingPathComponent("userdata/12345/config", isDirectory: true)
        try FileManager.default.createDirectory(at: statsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: userdata, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let configDir = dir.appendingPathComponent("config", isDirectory: true)
        try FileManager.default.createDirectory(at: configDir, withIntermediateDirectories: true)
        let loginUsers = """
        "users"
        {
            "76561197960278073"
            {
                "MostRecent" "1"
            }
        }
        """
        try loginUsers.write(to: configDir.appendingPathComponent("loginusers.vdf"), atomically: true, encoding: .utf8)

        // Bits 1 and 3 set (0b1010 = 10)
        let root: BKVNode = .section([
            ("crc", .int(42)),
            ("PendingChanges", .int(0)),
            ("5", .section([
                ("data", .int(0b1010)),
                ("AchievementTimes", .section([
                    ("1", .int(1700000001)),
                    ("3", .int(1700000003)),
                ]))
            ]))
        ])
        let statsURL = statsDir.appendingPathComponent("UserGameStats_12345_264710.bin")
        try BKV.serialize(root, rootName: "cache").write(to: statsURL)

        let defs = [
            AchievementDefinition(id: "ACH_ONE", statID: 5, bit: 1, name: "One", detail: "", hidden: false, permission: 0),
            AchievementDefinition(id: "ACH_THREE", statID: 5, bit: 3, name: "Three", detail: "", hidden: false, permission: 0),
        ]
        XCTAssertEqual(AchievementCatalog.earnedIDs(appID: 264710, definitions: defs, steamRoot: dir), ["ACH_ONE", "ACH_THREE"])

        let cleared = try AchievementCatalog.clearLocalUnlocks(
            appID: 264710, ids: ["ACH_ONE"], definitions: defs, steamRoot: dir)
        XCTAssertEqual(cleared, 1)
        XCTAssertEqual(AchievementCatalog.earnedIDs(appID: 264710, definitions: defs, steamRoot: dir), ["ACH_THREE"])
    }

    func testLocalDebuggerURLSupportsIPv6LoopbackAndFallback() throws {
        XCTAssertEqual(HubcapStoreBridge.debugListURLs.map(\.absoluteString), [
            "http://127.0.0.1:8080/json/list",
            "http://[::1]:8080/json/list",
        ])
        XCTAssertTrue(HubcapStoreBridge.isLocalDebuggerURL(
            try XCTUnwrap(URL(string: "ws://[::1]:8080/devtools/page/3366586BE55CB240AA861F23DB5A8B12"))))
        XCTAssertTrue(HubcapStoreBridge.isLocalDebuggerURL(
            try XCTUnwrap(URL(string: "ws://127.0.0.1:8080/devtools/page/ABC"))))
        XCTAssertTrue(HubcapStoreBridge.isLocalDebuggerURL(
            try XCTUnwrap(URL(string: "ws://localhost:8080/devtools/page/ABC"))))
        XCTAssertFalse(HubcapStoreBridge.isLocalDebuggerURL(
            try XCTUnwrap(URL(string: "ws://example.com:8080/devtools/page/ABC"))))
        XCTAssertFalse(HubcapStoreBridge.isLocalDebuggerURL(
            try XCTUnwrap(URL(string: "ws://[::1]:9090/devtools/page/ABC"))))
    }
}
