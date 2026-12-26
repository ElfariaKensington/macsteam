import XCTest
import CloudRedirectSupport
@testable import CloudRedirectKit

@MainActor final class EmbeddedCloudTests: XCTestCase {
    var root: URL!
    var disk: NativeStorage!
    var session: BackendStore!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let environment = ["CLOUDREDIRECT_CONFIG_HOME": root.path,
                           "CLOUDREDIRECT_STEAM_HOME": root.appendingPathComponent("steam").path]
        disk = NativeStorage(environment: environment)
        let login = disk.steam.appendingPathComponent("config/loginusers.vdf")
        try disk.files.createDirectory(at: login.deletingLastPathComponent(), withIntermediateDirectories: true)
        try #""users" { "76561197960265729" { "MostRecent" "1" "PersonaName" "Player" } }"#
            .write(to: login, atomically: true, encoding: .utf8)
        session = BackendStore(startup: false, onDemand: true, environment: environment)
    }

    override func tearDown() async throws {
        if let root { try FileManager.default.removeItem(at: root) }
    }

    func testFirstEnablePersistsLocalProviderAndDeduplicatesGameIDs() async throws {
        try await session.loadPreferences(checkRuntime: false)
        XCTAssertTrue(session.games.isEmpty)
        XCTAssertFalse(disk.files.fileExists(atPath: disk.configURL.path))
        try await session.setRedirect(true, appIDs: "620, 240 620")
        let content = try disk.configuration()
        XCTAssertEqual(content["enabled"] as? Bool, true)
        XCTAssertEqual(content["provider"] as? String, "local")
        XCTAssertEqual(content["apps"] as? [Int], [240, 620])
        for invalid in ["0", "-4", "16777216", "12.3", "bad"] {
            do { try await session.setRedirect(false, appIDs: invalid); XCTFail("Accepted invalid input") }
            catch { XCTAssertEqual(session.selectedAppIDs, "240, 620") }
        }
        XCTAssertTrue(session.isRedirecting)
    }

    func testUnreadableOrChangedSettingsCannotBeOverwritten() async throws {
        let path = disk.configURL
        try disk.write(["provider": "local", "enabled": true, "custom": "original"], to: path)
        try await session.loadPreferences(checkRuntime: false)
        try disk.write(["provider": "folder", "enabled": false, "custom": "external"], to: path)
        do { try await session.updateSetting("notificationsEnabled", value: false); XCTFail("Overwrote a newer file") }
        catch { XCTAssertEqual(disk.json(path)["custom"] as? String, "external") }
        try await session.loadPreferences(checkRuntime: false)
        try await session.updateSetting("notificationsEnabled", value: false)
        XCTAssertEqual(disk.json(path)["custom"] as? String, "external")
        let truncated = Data(#"{"provider":"folder""#.utf8)
        try truncated.write(to: path)
        do { try await session.setRedirect(true, appIDs: "620"); XCTFail("Overwrote a broken file") }
        catch { XCTAssertEqual(try Data(contentsOf: path), truncated) }
        do { try await session.loadPreferences(checkRuntime: false); XCTFail("Accepted a broken file") }
        catch { XCTAssertEqual(try Data(contentsOf: path), truncated) }
    }

    func testFolderSelectionIsAtomicAndRemoteOnlyGamesRemainVisible() async throws {
        let folder = root.appendingPathComponent("cloud")
        try disk.files.createDirectory(at: folder.appendingPathComponent("1/620"), withIntermediateDirectories: true)
        try disk.write(["provider": "local", "custom": 17], to: disk.configURL)
        try await session.loadPreferences(checkRuntime: false)
        do { try await session.chooseFolder(disk.configURL); XCTFail("Accepted a regular file") }
        catch { XCTAssertEqual(session.currentProvider, "local") }
        try await session.chooseFolder(folder)
        XCTAssertEqual(disk.json(disk.configURL)["sync_path"] as? String, folder.path)
        XCTAssertEqual(disk.json(disk.configURL)["sync_folder_path"] as? String, folder.path)
        XCTAssertEqual(session.currentProvider, "folder")
        XCTAssertTrue(session.games.isEmpty)
        try await session.loadGames()
        XCTAssertEqual(session.games.first?["appId"] as? Int, 620)
        XCTAssertEqual(session.cloudGames.count, 1)
        try await session.updateSetting("providerName", value: "local")
        try await session.loadGames()
        XCTAssertTrue(session.cloudGames.isEmpty)
        XCTAssertEqual(disk.json(disk.configURL)["custom"] as? Int, 17)
    }

    func testManualBackupRestoreAndRemovalKeepOtherGames() async throws {
        let save = disk.storage.appendingPathComponent("1/620/blobs/save.bin")
        let steamSave = disk.steam.appendingPathComponent("userdata/1/620/remote/game.sav")
        let unrelated = disk.storage.appendingPathComponent("1/621/blobs/save.bin")
        for url in [save, steamSave, unrelated] {
            try disk.files.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("before".utf8).write(to: url)
        }
        try await session.loadPreferences(checkRuntime: false)
        try await session.createBackup(620)
        XCTAssertEqual(session.backups.count, 1)
        XCTAssertEqual(session.backups.first?["fileCount"] as? Int, 2)
        let path = try XCTUnwrap(session.backups.first?["path"] as? String)
        try Data("after".utf8).write(to: save)
        try disk.files.removeItem(at: steamSave)
        let message = try await session.restore(path)
        XCTAssertTrue(message.contains("2 file(s), 0 skipped"), message)
        for url in [save, steamSave, unrelated] { XCTAssertEqual(try Data(contentsOf: url), Data("before".utf8)) }
        try await session.removeBackup(path)
        XCTAssertTrue(session.backups.isEmpty)
        XCTAssertTrue(disk.files.fileExists(atPath: save.path))
        do { try await session.removeBackup(unrelated.path); XCTFail("Deleted outside the backup folder") }
        catch { XCTAssertTrue(disk.files.fileExists(atPath: unrelated.path)) }
    }

    func testBackupsRejectEmptyGamesAndSymbolicLinks() async throws {
        try await session.loadPreferences(checkRuntime: false)
        do { try await session.createBackup(620); XCTFail("Created empty backup") }
        catch { XCTAssertTrue(session.backups.isEmpty) }
        let save = disk.storage.appendingPathComponent("1/620/blobs/save.bin")
        try disk.files.createDirectory(at: save.deletingLastPathComponent(), withIntermediateDirectories: true)
        let unrelated = root.appendingPathComponent("outside")
        try Data("outside".utf8).write(to: unrelated)
        try disk.files.createSymbolicLink(at: save, withDestinationURL: unrelated)
        do { try await session.removeGameData(620); XCTFail("Removed game with symbolic link") }
        catch {
            XCTAssertEqual(try Data(contentsOf: unrelated), Data("outside".utf8))
            XCTAssertTrue(disk.files.fileExists(atPath: save.path))
        }
        await session.readBackups()
        XCTAssertTrue(session.backups.isEmpty)
    }

    func testCloudFileActionRejectsStaleOrEmptySelectionsBeforeExecutingCommands() async throws {
        try await session.loadPreferences(checkRuntime: false)
        session.cloudAppID = 620
        session.cloudFiles = [["name": "chapter.sav"]]
        for (id, name) in [(240, "chapter.sav"), (620, "missing"), (620, "")] {
            do { try await session.refreshFiles(appID: id, removing: [name]); XCTFail("Accepted stale selection") }
            catch { XCTAssertTrue(error.localizedDescription.contains("Refresh")) }
        }
        XCTAssertFalse(session.cloudBusy)
    }
    func testInstalledNamesAndPinsAreResolvedFromFixturesWithoutAStoreRequest() async throws {
        try disk.write(["provider": "local"], to: disk.configURL)
        let extra = root.appendingPathComponent("Library A")
        try disk.files.createDirectory(at: extra.appendingPathComponent("steamapps"), withIntermediateDirectories: true)
        try disk.files.createDirectory(at: disk.steam.appendingPathComponent("steamapps"), withIntermediateDirectories: true)
        try "\"libraryfolders\" { \"0\" { \"path\" \"\(extra.path)\" } }"
            .write(to: disk.steam.appendingPathComponent("steamapps/libraryfolders.vdf"), atomically: true, encoding: .utf8)
        try #""AppState" { "appid" "620" "name" "Example Game" }"#
            .write(to: extra.appendingPathComponent("steamapps/appmanifest_620.acf"), atomically: true, encoding: .utf8)
        try disk.files.createDirectory(at: disk.storage.appendingPathComponent("1/620/blobs"), withIntermediateDirectories: true)
        try disk.files.createDirectory(at: session.scriptDirectory, withIntermediateDirectories: true)
        try "setManifestid(100, \"42\")\n-- setManifestid(200, \"41\")\n"
            .write(to: session.scriptDirectory.appendingPathComponent("620.lua"), atomically: true, encoding: .utf8)
        try await session.loadGames()
        XCTAssertEqual(session.games.first?["name"] as? String, "Example Game")
        await session.refreshPins()
        XCTAssertEqual(session.manifestGames.first?["name"] as? String, "Example Game")
        XCTAssertEqual(session.manifestGames.first?["pins"] as? Int, 1)
        XCTAssertFalse(disk.files.fileExists(atPath: disk.root.appendingPathComponent("store_cache.json").path))
    }

    func testAccountSwitchStopsStaleRecovery() async throws {
        let save = disk.storage.appendingPathComponent("1/620/blobs/save.bin")
        try disk.files.createDirectory(at: save.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("before".utf8).write(to: save)
        try await session.loadPreferences(checkRuntime: false)
        try await session.createBackup(620)
        let backup = try XCTUnwrap(session.backups.first?["path"] as? String)
        try Data("after".utf8).write(to: save)
        try #""users" { "76561197960265730" { "MostRecent" "1" "PersonaName" "Other" } }"#
            .write(to: disk.steam.appendingPathComponent("config/loginusers.vdf"), atomically: true, encoding: .utf8)
        do { _ = try await session.restore(backup); XCTFail("Accepted stale recovery") }
        catch is CloudSettingsChanged { XCTAssertEqual(try Data(contentsOf: save), Data("after".utf8)) }
        try await session.loadPreferences(checkRuntime: false)
        await session.readBackups()
        XCTAssertTrue(session.backups.isEmpty)
        do { try await session.removeBackup(backup); XCTFail("Deleted another account's backup") }
        catch { XCTAssertTrue(disk.files.fileExists(atPath: backup)) }
    }

    func testCredentialHelperUsesBundledCopyUntilInstalled() async throws {
        let installed = root.appendingPathComponent("installed")
        let bundled = root.appendingPathComponent("bundled")
        XCTAssertEqual(ProviderCredentials.helper(installed: installed, bundled: bundled), bundled)
        try Data().write(to: installed)
        try disk.files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: installed.path)
        XCTAssertEqual(ProviderCredentials.helper(installed: installed, bundled: bundled), bundled)
        try disk.files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: installed.path)
        XCTAssertEqual(ProviderCredentials.helper(installed: installed, bundled: bundled), installed)
    }

    func testCancelledCommandReturnsAndNextCommandCanRun() async throws {
        let command = NativeCommand()
        let work = Task { try await command.run(URL(fileURLWithPath: "/bin/sleep"), ["15"]) }
        try await Task.sleep(for: .milliseconds(60))
        let start = Date()
        work.cancel()
        do { _ = try await work.value; XCTFail("Cancelled process reported success") }
        catch is CancellationError { XCTAssertLessThan(Date().timeIntervalSince(start), 2) }
        let next = try await NativeCommand().run(URL(fileURLWithPath: "/usr/bin/true"), [])
        XCTAssertEqual(next.status, 0)
    }
}
