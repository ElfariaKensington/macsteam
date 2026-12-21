import Foundation
import JavaScriptCore
import XCTest
@testable import MacsteamApp

final class AchievementProgressTests: XCTestCase {
    func testEarnedAchievementsUseRecentAccountsCache() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let config = root.appendingPathComponent("config")
        let stats = root.appendingPathComponent("appcache/stats")
        try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: stats, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let users = """
            "users"
            {
                "76561197960265770"
                {
                    "timestamp" "200"
                }
                "76561197960265771"
                {
                    "timestamp" "100"
                }
            }
            """
        try Data(users.utf8).write(to: config.appendingPathComponent("loginusers.vdf"))

        // Stat 7 has two unlocked bits. Only bit 0 has an earned timestamp.
        func number(_ key: String, _ value: UInt32) -> [UInt8] {
            [2] + Array(key.utf8) + [0] + withUnsafeBytes(of: value.littleEndian) { Array($0) }
        }
        func writeStats(account: Int, mask: UInt32, time: UInt32) throws {
            var bytes: [UInt8] = [0] + Array("cache".utf8) + [0, 0, 55, 0]
            bytes += number("data", mask)
            bytes += [0] + Array("AchievementTimes".utf8) + [0]
            bytes += number("0", time)
            bytes += number("1", UInt32(AchievementCatalog.manualUnlockTimestamp))
            bytes += [8, 8, 8]
            try Data(bytes).write(to: stats.appendingPathComponent("UserGameStats_\(account)_123.bin"))
        }
        try writeStats(account: 42, mask: 3, time: 1_700_000_000)
        try writeStats(account: 43, mask: 4, time: 0)
        let definitions = ["EARNED", "MANUAL", "OTHER_ACCOUNT"].enumerated().map { bit, id in
            AchievementDefinition(id: id, statID: 7, bit: bit, name: id, detail: "",
                                  hidden: false, permission: 0)
        }
        XCTAssertEqual(AchievementCatalog.earnedIDs(appID: 123, definitions: definitions, steamRoot: root),
                       ["EARNED"])
    }

    @MainActor
    func testStatsBeforeSchemaAndSchemaReplacement() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        func section(_ key: String, _ contents: [UInt8]) -> [UInt8] {
            [0] + Array(key.utf8) + [0] + contents + [8]
        }
        func number(_ key: String, _ value: UInt32) -> [UInt8] {
            [2] + Array(key.utf8) + [0] + withUnsafeBytes(of: value.littleEndian) { Array($0) }
        }
        func schema(_ id: String) -> Data {
            let name = [UInt8(1)] + Array("name".utf8) + [0] + Array(id.utf8) + [0]
            let group = number("type", 4) + section("bits", section("31", name))
            return Data(section("123", section("stats", section("7", group))))
        }
        let stats = dir.appendingPathComponent("UserGameStats_42_123.bin")
        let definitions = dir.appendingPathComponent("UserGameStatsSchema_123.bin")
        let data = number("data", 1 << 31) + section("AchievementTimes", number("31", 1_700_000_000))
        try Data(section("cache", section("7", data))).write(to: stats)
        let bridge = SteamQueryCacheAchievementBridge()
        XCTAssertTrue(bridge.loadEarnedMap(in: dir).isEmpty)
        try Data([0, 0]).write(to: definitions)
        XCTAssertTrue(bridge.loadEarnedMap(in: dir).isEmpty)
        try schema("FIRST").write(to: definitions, options: .atomic)
        XCTAssertEqual(bridge.loadEarnedMap(in: dir), ["42": ["123": ["FIRST": 1_700_000_000]]])
        try schema("OTHER").write(to: definitions, options: .atomic)
        XCTAssertEqual(bridge.loadEarnedMap(in: dir), ["42": ["123": ["OTHER": 1_700_000_000]]])
    }

    @MainActor
    func testProgressRefreshAndAccountScope() throws {
        for version in ["schema", "schema_v2"] {
            let js = try XCTUnwrap(JSContext())
            js.exceptionHandler = { _, error in XCTFail(error?.toString() ?? "JavaScript error") }
            js.evaluateScript("""
                const window = globalThis, refreshed = [];
                const id = (76561197960265728n + 42n).toString();
                const other = (BigInt(id) + 1n).toString();
                const group = {id: 0, achievements: [{internal_key: 8, api_name: 'FIRST'}]};
                const profile = {queryKey: ['achievements', 123, 'user_achievements', id],
                    state: {data: {steamid: id, achievements: {8: {progress: 3}}}}};
                const queries = [profile,
                    {queryKey: ['achievements', 123, 'local_user_achievements', id]},
                    {queryKey: ['achievements', 123, 'local_user_achievements', other]}];
                let notify;
                const cache = {getAll: () => queries, subscribe: fn => notify = fn};
                window.__macsteamQC = {getQueryCache: () => cache,
                    invalidateQueries: args => refreshed.push(args),
                    setQueryData: (key, data) => profile.state.data = data};
                """)
            let payload = #"{"earned":{"42":{"123":{"FIRST":1700000000}}},"hidden":{"123":["FIRST"]}}"#
            let expression = SteamQueryCacheAchievementBridge.refreshExpression(json: payload)
            XCTAssertEqual(js.evaluateScript(expression)?.toString(), "installed")
            js.evaluateScript("""
                const schema = {queryKey: ['achievements', 123, '\(version)'], state: {data: {groups: [group]}}};
                queries.push(schema);
                notify({query: schema});
                """)
            XCTAssertEqual(js.evaluateScript("profile.state.data.achievements[8].unlock_time")?.toInt32(), 1_700_000_000)
            XCTAssertEqual(js.evaluateScript("profile.state.data.achievements[8].progress")?.toInt32(), 3)
            XCTAssertEqual(js.evaluateScript("profile.state.data.groups[0].completed_achievements")?.toInt32(), 1)
            js.evaluateScript(expression)
            XCTAssertEqual(js.evaluateScript("refreshed.length === 1 && refreshed[0].exact && refreshed[0].queryKey[3] === id")?.toBool(), true)
            js.evaluateScript("profile.state.data = {steamid: other, achievements: {}}; notify({query: profile})")
            XCTAssertEqual(js.evaluateScript("Object.keys(profile.state.data.achievements).length")?.toInt32(), 0)
        }
    }
}

final class SteamAchievementUploaderTests: XCTestCase {
    func testReadsResponseAlongsideSteamDiagnostics() {
        let output = """
            [S_API] SteamAPI_Init(): Loaded steamclient.dylib OK.
            {"ok":true,"message":"Uploaded 1 achievement."}
            Steam API shutdown
            """
        let result = SteamAchievementUploader.response(from: Data(output.utf8))

        XCTAssertTrue(result.ok)
        XCTAssertEqual(result.message, "Uploaded 1 achievement.")
    }
}
