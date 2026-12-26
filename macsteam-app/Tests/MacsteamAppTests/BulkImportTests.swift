import XCTest
import Foundation
@testable import MacsteamApp

final class BulkImportTests: XCTestCase {
    private func scratchDir(_ label: String = "bulk-import") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("macsteam-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func makeZip(from directory: URL, to archive: URL) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        proc.arguments = ["-qr", archive.path, "."]
        proc.currentDirectoryURL = directory
        try proc.run()
        proc.waitUntilExit()
        XCTAssertEqual(proc.terminationStatus, 0, "zip failed with status \(proc.terminationStatus)")
    }

    private func hexKey(_ seed: Int) -> String {
        String(format: "%064x", seed)
    }

    // MARK: - LuaManifestParser

    func testLuaToolsSharedDepotsAndKeylessDLCsDoNotHijackOwnership() {
        let lua = """
        -- Generated with Luie @ https://lua.tools/
        -- 1145360 - Hades
        -- Generated 2026-12-18 10:30:39 UTC
        -- # Depots (Total/DLC/Shared): 8/2/2

        -- Main AppID
        addappid(1145360, 1, "\(hexKey(1))")

        -- Main Depots
        addappid(1145361, 1, "\(hexKey(2))") -- (windows)
        setManifestid(1145361, "5173085471687919135", 11406885121)
        addappid(1145364, 1, "\(hexKey(3))") -- (macos, 64-bit)
        setManifestid(1145364, "6896671991921324741", 11477880344)

        -- DLC's (no depot keys required)
        addappid(1199000) -- Free Pack

        -- DLC's (with depot keys)
        -- Hades Original Soundtrack (AppID: 1206340)
        addappid(1206340)
        addappid(1206340, 1, "\(hexKey(4))")
        setManifestid(1206340, "1347596415684508815", 370162265)
        addappid(1206341, 1, "\(hexKey(5))")

        -- Shared Depots (Runtimes / Launchers / ETC)
        addappid(228988, 1, "\(hexKey(6))") -- (windows)
        addappid(229006, 1, "\(hexKey(7))") -- (windows)
        """

        let script = LuaManifestParser.parse(lua)
        XCTAssertEqual(script.mainAppID, 1145360)
        XCTAssertEqual(script.dlcAppIDs, [1199000, 1206340])
        XCTAssertEqual(script.depotKeys.count, 7)

        let owner = script.depotOwner
        XCTAssertEqual(owner[1145360], 1145360)
        XCTAssertEqual(owner[1145361], 1145360)
        XCTAssertEqual(owner[1145364], 1145360)
        XCTAssertEqual(owner[1206340], 1206340)
        XCTAssertEqual(owner[1206341], 1206340)
        // Shared depots after DLC section must remain owned by main app, not last DLC.
        XCTAssertEqual(owner[228988], 1145360)
        XCTAssertEqual(owner[229006], 1145360)
    }

    func testCommentlessDLCsBeforeBaseDepotsKeepBaseDepotUnderMainApp() {
        // Real regression observed on Silent Hill 2 (2124490) and Silent Hill f (2947440).
        let lua = """
        addappid(2124490)
        addappid(3097490)
        addappid(3097500)
        addappid(2124491, 1, "\(hexKey(10))")
        addappid(2951541, 1, "\(hexKey(11))")
        """

        let script = LuaManifestParser.parse(lua)
        XCTAssertEqual(script.mainAppID, 2124490)
        XCTAssertEqual(script.dlcAppIDs, [3097490, 3097500])
        XCTAssertEqual(script.depotOwner[2124491], 2124490)
        XCTAssertEqual(script.depotOwner[2951541], 2124490)
    }

    func testCommentlessDLCWithMatchingDepotRangeStillOwnsItsDepot() {
        let lua = """
        addappid(1000)
        addappid(1001, 1, "\(hexKey(1))")
        addappid(2000)
        addappid(2000, 1, "\(hexKey(2))")
        addappid(2001, 1, "\(hexKey(3))")
        """

        let script = LuaManifestParser.parse(lua)
        XCTAssertEqual(script.depotOwner[1001], 1000)
        XCTAssertEqual(script.depotOwner[2000], 2000)
        XCTAssertEqual(script.depotOwner[2001], 2000)
    }

    func testSingleQuotesTwoArgAndMultiCallLinesParse() {
        let lua = """
        addappid(5000); addappid(5001, 1, '\(hexKey(20))')
        addappid(5002, '\(hexKey(21))')
        setManifestid(5001, '123456789012345', 999); setManifestid(5002, "987654321098765")
        """

        let script = LuaManifestParser.parse(lua)
        XCTAssertEqual(script.mainAppID, 5000)
        XCTAssertEqual(script.depotKeys.map(\.depotID), [5001, 5002])
        XCTAssertEqual(script.manifests.count, 2)
        XCTAssertEqual(script.manifests[0], LuaManifestRef(depotID: 5001, manifestGID: "123456789012345"))
        XCTAssertEqual(script.manifests[1], LuaManifestRef(depotID: 5002, manifestGID: "987654321098765"))
    }

    // MARK: - ZipImporter bulk collections

    func testFlat100GameLuaToolsCollectionZipImportsAllGamesAndScopesManifests() throws {
        let root = try scratchDir("flat-100")
        let staging = root.appendingPathComponent("stage", isDirectory: true)
        let macosx = staging.appendingPathComponent("__MACOSX", isDirectory: true)
        try FileManager.default.createDirectory(at: macosx, withIntermediateDirectories: true)

        // AppleDouble junk must never break or shadow real .lua files.
        try Data([0x00, 0x05, 0x16, 0x07, 0xff]).write(to: macosx.appendingPathComponent("._100000.lua"))
        try Data([0x00, 0x05, 0x16, 0x07, 0xff]).write(to: staging.appendingPathComponent("._100000.lua"))

        for i in 0..<100 {
            let appID = 100000 + i * 100
            let baseDepot = appID + 1
            let dlcID = appID + 50
            let gid = String(7000000000000000000 + i)
            let lua = """
            -- Generated with Luie @ https://lua.tools/
            -- \(appID) - Test Game \(i)
            -- Generated 2026-12-26 10:00:00 UTC
            -- # Depots (Total/DLC/Shared): 2/1/0

            -- Main AppID
            addappid(\(appID), 1, "\(hexKey(appID))")
            -- Main Depots
            addappid(\(baseDepot), 1, "\(hexKey(baseDepot))")
            setManifestid(\(baseDepot), "\(gid)", 123456)
            -- DLC's (with depot keys)
            -- Test DLC \(i) (AppID: \(dlcID))
            addappid(\(dlcID))
            addappid(\(dlcID), 1, "\(hexKey(dlcID))")
            """
            try lua.write(to: staging.appendingPathComponent("\(appID).lua"),
                          atomically: true, encoding: .utf8)
            try Data([0xd0, 0x17, 0xf6, 0x71]).write(
                to: staging.appendingPathComponent("\(baseDepot)_\(gid).manifest"))
        }

        let archive = root.appendingPathComponent("collection100.zip")
        try makeZip(from: staging, to: archive)

        let plans = try ZipImporter.buildPlans(from: archive)
        defer { for d in Set(plans.map(\.extractDir)) { ZipImporter.cleanup(d) } }

        XCTAssertEqual(plans.count, 100)
        XCTAssertEqual(Set(plans.compactMap(\.mainAppID)).count, 100)
        for plan in plans {
            // Each game in a flat bulk archive should only claim its own manifest.
            XCTAssertEqual(plan.manifestFiles.count, 1)
            XCTAssertFalse((plan.luaTitle ?? "").contains("Generated with Luie"))
            XCTAssertTrue((plan.luaTitle ?? "").hasPrefix("Test Game "))
        }

        // Merge all 100 plans into ConfigStore and verify lossless YAML round-trip.
        let cfgURL = root.appendingPathComponent("config.yaml")
        let bakURL = root.appendingPathComponent("backups", isDirectory: true)
        let store = ConfigStore(configFile: cfgURL, backupDir: bakURL)
        store.load()
        try store.mutate { cfg in
            for plan in plans { _ = ZipImporter.merge(plan, into: &cfg) }
        }

        let reloaded = ConfigStore(configFile: cfgURL, backupDir: bakURL)
        reloaded.load()
        XCTAssertEqual(reloaded.config.apps.count, 200)
        XCTAssertEqual(reloaded.config.topLevelApps.count, 100)
        XCTAssertEqual(reloaded.config.depotKeyGroups.count, 200)
        XCTAssertEqual(reloaded.config.packageIds, [Paths.defaultInjectionPackage])
    }

    func testWrapperFolderAndNestedZipCollectionsAllImport() throws {
        let root = try scratchDir("nested-collections")

        // 1) Wrapper folder containing game subdirectories: Collection/GameA/1001.lua
        let wrapSub = root.appendingPathComponent("wrap-sub", isDirectory: true)
        for id in [2001, 2002, 2003] {
            let dir = wrapSub.appendingPathComponent("MyCollection/Game-\(id)", isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try "addappid(\(id))\naddappid(\(id + 1), 1, \"\(hexKey(id))\")\n"
                .write(to: dir.appendingPathComponent("\(id).lua"), atomically: true, encoding: .utf8)
            try Data([1, 2, 3, 4]).write(to: dir.appendingPathComponent("\(id + 1)_999.manifest"))
        }
        let wrapSubZip = root.appendingPathComponent("wrap-sub.zip")
        try makeZip(from: wrapSub, to: wrapSubZip)
        let wrapSubPlans = try ZipImporter.buildPlans(from: wrapSubZip)
        defer { for d in Set(wrapSubPlans.map(\.extractDir)) { ZipImporter.cleanup(d) } }
        XCTAssertEqual(Set(wrapSubPlans.compactMap(\.mainAppID)), [2001, 2002, 2003])
        XCTAssertTrue(wrapSubPlans.allSatisfy { $0.manifestFiles.count == 1 })

        // 2) Archive containing nested per-game .zip files
        let nestedStage = root.appendingPathComponent("nested-stage", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedStage, withIntermediateDirectories: true)
        for id in [3001, 3002] {
            let innerStage = root.appendingPathComponent("inner-\(id)", isDirectory: true)
            try FileManager.default.createDirectory(at: innerStage, withIntermediateDirectories: true)
            try "addappid(\(id))\naddappid(\(id + 1), 1, \"\(hexKey(id))\")\n"
                .write(to: innerStage.appendingPathComponent("\(id).lua"), atomically: true, encoding: .utf8)
            try makeZip(from: innerStage, to: nestedStage.appendingPathComponent("\(id).zip"))
        }
        let outerZip = root.appendingPathComponent("outer.zip")
        try makeZip(from: nestedStage, to: outerZip)
        let nestedPlans = try ZipImporter.buildPlans(from: outerZip)
        defer { for d in Set(nestedPlans.map(\.extractDir)) { ZipImporter.cleanup(d) } }
        XCTAssertEqual(Set(nestedPlans.compactMap(\.mainAppID)), [3001, 3002])
    }

    @MainActor
    func testLuaToolsManifestInstallerPreservesNonEmptyLuaReceipt() throws {
        let root = try scratchDir("luatools-receipt")
        let cfgURL = root.appendingPathComponent("config.yaml")
        let bakURL = root.appendingPathComponent("backups", isDirectory: true)
        let luaDir = root.appendingPathComponent("hubcap-lua", isDirectory: true)
        let depotCache = root.appendingPathComponent("depotcache", isDirectory: true)
        let store = ConfigStore(configFile: cfgURL, backupDir: bakURL)
        store.load()

        let luaText = """
        -- Generated with Luie @ https://lua.tools/
        -- 683320 - GRIS
        addappid(683320, 1, "\(hexKey(683320))")
        addappid(683323, 1, "\(hexKey(683323))")
        setManifestid(683323, "8568589837533229382", 4017217201)
        """
        let res = try LuaToolsManifestInstaller.installManifest(
            data: Data(luaText.utf8),
            appID: 683320,
            store: store,
            luaDirectory: luaDir,
            depotCache: depotCache)

        XCTAssertEqual(res.appID, 683320)
        XCTAssertEqual(res.title, "GRIS")
        let savedLua = try String(contentsOf: luaDir.appendingPathComponent("683320.lua"), encoding: .utf8)
        XCTAssertEqual(savedLua, luaText)

        // Zip manifest install must also clean up its temporary extract directory.
        let stage = root.appendingPathComponent("zip-stage", isDirectory: true)
        try FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
        try luaText.write(to: stage.appendingPathComponent("683320.lua"), atomically: true, encoding: .utf8)
        try Data([9, 8, 7]).write(to: stage.appendingPathComponent("683323_8568589837533229382.manifest"))
        let zipURL = root.appendingPathComponent("683320.zip")
        try makeZip(from: stage, to: zipURL)
        let zipData = try Data(contentsOf: zipURL)

        let tmpRoot = FileManager.default.temporaryDirectory
        let beforeDirs = Set((try? FileManager.default.contentsOfDirectory(atPath: tmpRoot.path)) ?? [])
        let zipRes = try LuaToolsManifestInstaller.installManifest(
            data: zipData,
            appID: 683320,
            store: store,
            luaDirectory: luaDir,
            depotCache: depotCache)
        let afterDirs = Set((try? FileManager.default.contentsOfDirectory(atPath: tmpRoot.path)) ?? [])
        let leaked = afterDirs.subtracting(beforeDirs).filter { $0.hasPrefix("macsteam-") }
        XCTAssertEqual(zipRes.manifestCount, 1)
        XCTAssertTrue(leaked.isEmpty, "Leaked temp extract dirs: \(leaked)")
    }
}
