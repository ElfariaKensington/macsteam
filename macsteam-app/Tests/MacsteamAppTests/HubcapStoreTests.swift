import AppKit
import XCTest
import Foundation
@testable import MacsteamApp

private final class HubcapMockProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (Int, Data))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let (status, data) = try Self.handler!(request)
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status,
                httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

private final class HubcapRequestLog: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []
    func append(_ path: String) { lock.withLock { values.append(path) } }
    var paths: [String] { lock.withLock { values } }
}

@MainActor
final class HubcapStoreTests: XCTestCase {
    private var savedProvider = LuaProvider.current

    override func setUp() {
        super.setUp()
        savedProvider = LuaProvider.current
        LuaProvider.current = .hubcap
    }

    override func tearDown() {
        LuaProvider.current = savedProvider
        super.tearDown()
    }

    private func scratch() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("hubcap-tests-\(UUID())")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func zip(_ root: URL, name: String = "123_456.manifest", bytes: Data? = nil) throws -> Data {
        let source = root.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let file = source.appendingPathComponent(name)
        try (bytes ?? Data([0xd0, 0x17, 0xf6, 0x71, 0x01, 0x00])).write(to: file)
        let archive = source.appendingPathComponent("archive.zip")
        let result = Subprocess.run("/usr/bin/zip", ["-j", archive.path, file.path])
        XCTAssertEqual(result.code, 0)
        return try Data(contentsOf: archive)
    }

    private func client(_ handler: @escaping (URLRequest) throws -> (Int, Data)) -> HubcapClient {
        HubcapMockProtocol.handler = handler
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HubcapMockProtocol.self]
        return HubcapClient(session: URLSession(configuration: configuration))
    }

    func testCEFMarkerIsBesideTheUnbundledClient() throws {
        let root = try scratch()
        let client = root.appendingPathComponent("Steam.AppBundle/Steam/Contents/MacOS")
        try FileManager.default.createDirectory(at: client, withIntermediateDirectories: true)
        try HubcapStoreBridge.enableCEFDebugging(in: client)
        let marker = client.appendingPathComponent(".cef-enable-remote-debugging")
        XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent(marker.lastPathComponent).path))
        try HubcapStoreBridge.enableCEFDebugging(in: client)
        XCTAssertEqual(try Data(contentsOf: marker).count, 0)
        let absent = root.appendingPathComponent("uninstalled-client")
        try HubcapStoreBridge.enableCEFDebugging(in: absent)
        XCTAssertFalse(FileManager.default.fileExists(atPath: absent.path))
    }

    func testInstalledStateComesFromAppManifestsInEveryLibrary() throws {
        let root = try scratch()
        let steam = root.appendingPathComponent("Steam")
        let other = root.appendingPathComponent("Games")
        for dir in [steam, other] {
            try FileManager.default.createDirectory(at: dir.appendingPathComponent("steamapps"), withIntermediateDirectories: true)
        }
        try "\"libraryfolders\" { \"1\" { \"path\" \"\(other.path)\" } }".write(
            to: steam.appendingPathComponent("steamapps/libraryfolders.vdf"), atomically: true, encoding: .utf8)
        func manifest(_ library: URL, _ id: Int, flags: Int) throws {
            try "\"AppState\" { \"appid\" \"\(id)\" \"StateFlags\" \"\(flags)\" }".write(
                to: library.appendingPathComponent("steamapps/appmanifest_\(id).acf"), atomically: true, encoding: .utf8)
        }
        try manifest(steam, 620, flags: 4)        // fully installed
        try manifest(other, 400, flags: 4)        // installed on another library
        try manifest(steam, 730, flags: 1026)     // downloading / update required, not installed
        XCTAssertTrue(SteamInstallState.isFullyInstalled(appID: 620, steamRoot: steam))
        XCTAssertTrue(SteamInstallState.isFullyInstalled(appID: 400, steamRoot: steam))
        XCTAssertFalse(SteamInstallState.isFullyInstalled(appID: 730, steamRoot: steam))
        XCTAssertFalse(SteamInstallState.isFullyInstalled(appID: 999, steamRoot: steam))
        XCTAssertFalse(SteamInstallState.isFullyInstalled(appID: 0, steamRoot: steam))
    }

    @MainActor
    func testStatusReportsInstalledSoTheStoreCardCanHide() throws {
        let root = try scratch()
        try FileManager.default.createDirectory(at: root.appendingPathComponent("steamapps"), withIntermediateDirectories: true)
        try "\"AppState\" { \"StateFlags\" \"4\" }".write(
            to: root.appendingPathComponent("steamapps/appmanifest_620.acf"), atomically: true, encoding: .utf8)
        let installer = HubcapStoreInstaller(client: client { _ in (200, Data()) })
        XCTAssertEqual(installer.status(appID: 620, steamRoot: root)["installed"] as? Bool, true)
        XCTAssertEqual(installer.status(appID: 621, steamRoot: root)["installed"] as? Bool, false)
    }

    func testStoreURLsAreScopedToSteamAppPages() {
        XCTAssertEqual(HubcapStoreBridge.storeAppID("https://store.steampowered.com/app/620/Portal_2/"), 620)
        for value in ["http://store.steampowered.com/app/620/", "https://store.steampowered.com.evil/app/620/",
                      "https://store.steampowered.com/sub/620/", "https://store.steampowered.com/app/0/",
                      "https://store.steampowered.com/app/2147483648/", "https://store.steampowered.com:444/app/620/"] {
            XCTAssertNil(HubcapStoreBridge.storeAppID(value), value)
        }
    }

    func testArchiveContainsActualRequestedDepotManifest() throws {
        let archive = try zip(scratch())
        let output = try HubcapManifestArchive.unpack(archive,
            references: [LuaManifestRef(depotID: 123, manifestGID: "456")])
        defer { try? FileManager.default.removeItem(at: output) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: output.appendingPathComponent("123_456.manifest").path))
    }

    func testMissingOrInvalidManifestFailsBeforeConfigChange() throws {
        let root = try scratch()
        let archive = try zip(root)
        XCTAssertThrowsError(try HubcapManifestArchive.unpack(archive,
            references: [LuaManifestRef(depotID: 123, manifestGID: "999")]))
        let invalid = try zip(root, bytes: Data("<html>not a depot manifest</html>".utf8))
        XCTAssertThrowsError(try HubcapManifestArchive.unpack(invalid, references: []))
    }

    func testInstallCommitsFilesAndConfigBeforeActivationAndReusesDownloads() async throws {
        let root = try scratch()
        let archive = try zip(root)
        let lua = "addappid(42)\naddappid(123, 1, \"\(String(repeating: "a", count: 64))\")\nsetManifestid(123, \"456\")"
        let log = HubcapRequestLog()
        let api = client { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer smm_" + String(repeating: "0", count: 96))
            log.append(request.url!.path)
            return (200, request.url!.path.contains("/lua/") ? Data(lua.utf8) : archive)
        }
        let store = ConfigStore(configFile: root.appendingPathComponent("config.yaml"), backupDir: root.appendingPathComponent("backups"))
        let depot = root.appendingPathComponent("depotcache")
        var activations = 0
        let installer = HubcapStoreInstaller(client: api, store: store,
            luaDirectory: root.appendingPathComponent("lua"), depotCache: depot, apiKey: { "smm_" + String(repeating: "0", count: 96) }, activate: { appID in
                XCTAssertEqual(appID, 42)
                XCTAssertTrue(store.config.apps.contains(42))
                XCTAssertTrue(FileManager.default.fileExists(atPath: depot.appendingPathComponent("123_456.manifest").path))
                activations += 1
                if activations == 1 { throw HubcapStoreError(message: "Simulated delayed Steam refresh") }
            })
        do { try await installer.install(appID: 42); XCTFail("Expected activation failure") } catch {}
        XCTAssertEqual(log.paths.count, 2)
        try await installer.install(appID: 42)
        XCTAssertEqual(log.paths.count, 2, "Retry must not consume additional Hubcap downloads")
        XCTAssertEqual(activations, 2)
        XCTAssertEqual(Set(log.paths), ["/api/v1/lua/42", "/api/v1/manifest/42"])
    }

    func testWrongAppLuaNeverUpdatesConfiguration() async throws {
        let root = try scratch()
        let archive = try zip(root)
        let api = client { request in
            (200, request.url!.path.contains("/lua/") ? Data("addappid(99)".utf8) : archive)
        }
        let store = ConfigStore(configFile: root.appendingPathComponent("config.yaml"), backupDir: root.appendingPathComponent("backups"))
        let installer = HubcapStoreInstaller(client: api, store: store, luaDirectory: root.appendingPathComponent("lua"),
            depotCache: root.appendingPathComponent("depotcache"), apiKey: { "smm_" + String(repeating: "0", count: 96) }, activate: { _ in XCTFail("Must not activate") })
        do { try await installer.install(appID: 42); XCTFail("Must reject mismatched Lua") }
        catch { XCTAssertTrue(error.localizedDescription.contains("different game")) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("config.yaml").path))
    }

    func testFailedDownloadLeavesExistingConfigurationUntouched() async throws {
        let root = try scratch()
        let config = root.appendingPathComponent("config.yaml")
        let original = "Apps:\n  - 100\nPackageIds:\n  - 20200\n"
        try original.write(to: config, atomically: true, encoding: .utf8)
        let api = client { _ in (429, Data()) }
        let store = ConfigStore(configFile: config, backupDir: root.appendingPathComponent("backups"))
        let installer = HubcapStoreInstaller(client: api, store: store, luaDirectory: root.appendingPathComponent("lua"),
            depotCache: root.appendingPathComponent("depotcache"), apiKey: { "smm_" + String(repeating: "0", count: 96) }, activate: { _ in XCTFail("Must not activate") })
        do { try await installer.install(appID: 42); XCTFail("Must reject rate limiting") }
        catch { XCTAssertTrue(error.localizedDescription.lowercased().contains("limit")) }
        XCTAssertEqual(try String(contentsOf: config, encoding: .utf8), original)
    }
}

final class StorePosterTests: XCTestCase {
    @MainActor
    func testRemovalFromBothProvidersPersistsAndKeepsUnrelatedApps() throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = ConfigStore(configFile: root.appendingPathComponent("config.yaml"),
                                backupDir: root.appendingPathComponent("backups"), autoSyncSteam: false)
        var updates = 0
        let steam = GamesViewController(store: store, onConfigChanged: { updates += 1 })
        let hubcap = HubcapViewController(store: store, onConfigChanged: { updates += 1 })
        let game = GamesViewController.featured[0]
        let unavailable = HubcapGame(id: String(game.id), name: game.name, manifestAvailable: false)
        for provider in 0...1 {
            try store.mutate {
                $0.apps = [game.id, 201, 202]
                $0.appParents[201] = game.id
            }
            let entry = provider == 0 ? steam.poster(for: game) : hubcap.poster(for: unavailable)
            XCTAssertTrue(entry.enabled && entry.complete)
            XCTAssertEqual(entry.actionTitle, "Remove")
            entry.action()
            XCTAssertFalse(store.containsApp(game.id))
            XCTAssertFalse(store.containsApp(201))
            XCTAssertTrue(store.containsApp(202))
            store.load()
            XCTAssertEqual(store.config.apps, [202])
            XCTAssertEqual(updates, provider + 1)
            XCTAssertEqual(steam.poster(for: game).actionTitle, "Add")
            XCTAssertFalse(hubcap.poster(for: unavailable).enabled)
        }
    }

    func testFailedRemovalDoesNotChangeInMemoryState() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("config.yaml")
        let store = ConfigStore(configFile: file, backupDir: root.appendingPathComponent("backups"),
                                autoSyncSteam: false)
        try store.mutate { $0.apps = [201, 202] }
        try FileManager.default.moveItem(at: file, to: root.appendingPathComponent("original"))
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        XCTAssertTrue(store.containsApp(201))
        XCTAssertThrowsError(try store.removeApps([201]))
        XCTAssertTrue(store.containsApp(201))
        XCTAssertEqual(store.config.apps, [201, 202])
    }

    func testSteamPageParsingAndOffsetAcrossDuplicates() throws {
        let data = Data(#"""
        {"items":[
          {"name":"One","logo":"https://shared.steamstatic.com/steam/apps/1/capsule.jpg"},
          {"name":"Bundle","logo":"https://shared.steamstatic.com/steam/bundles/12/capsule.jpg"},
          {"name":"Two","logo":"https://shared.steamstatic.com/steam/apps/2/asset/capsule.jpg?t=123"},
          {"name":"Two","logo":"https://shared.steamstatic.com/steam/apps/2/capsule.jpg"},
          {"name":"Missing"}
        ]}
        """#.utf8)
        let page = try SteamCatalogPage(data: data)
        XCTAssertEqual(page.games.map(\.id), [1, 2, 2])
        XCTAssertFalse(page.hasMore)
        var catalog = StoreCatalog(seed: [page.games[0]])
        XCTAssertEqual(catalog.append(page.games, consumed: page.consumed, more: true), 1..<2)
        XCTAssertEqual(catalog.items.map(\.id), [1, 2])
        XCTAssertEqual(catalog.offset, 5)
        XCTAssertTrue(catalog.hasMore)
        XCTAssertTrue(catalog.append(page.games, consumed: page.consumed, more: true).isEmpty)
        XCTAssertFalse(catalog.hasMore)
        XCTAssertThrowsError(try SteamCatalogPage(data: Data("{}".utf8)))
        var hubcap = StoreCatalog<HubcapGame>()
        hubcap.append([.init(id: "2", name: "Z")], consumed: 1, more: true)
        hubcap.append([.init(id: "1", name: "A")], consumed: 1, more: true)
        XCTAssertEqual(hubcap.items.map(\.id), ["2", "1"])
        hubcap.append([], consumed: 0, more: true)
        XCTAssertFalse(hubcap.hasMore)
    }

    @MainActor
    func testScrollAppendsWithoutRecreatingVisibleItems() async throws {
        _ = NSApplication.shared
        let frame = NSRect(x: 0, y: 0, width: 680, height: 540)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        var total = 80
        let grid = StorePosterGrid(count: { total }) { index in
            .init(id: nil, name: "Game \(index)", detail: "", actionTitle: "Add",
                  enabled: true, complete: false, action: {})
        }
        grid.beginSearch("Game")
        let collection = try XCTUnwrap(grid.documentView as? NSCollectionView)
        var nearEnd = false
        grid.onNearEnd = { nearEnd = true }
        window.contentView = grid
        grid.reloadData()
        grid.layoutSubtreeIfNeeded()
        collection.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(collection.frame.height, 3000)
        nearEnd = false
        grid.contentView.scroll(to: NSPoint(x: 0, y: 40))
        XCTAssertFalse(nearEnd)
        for _ in 0..<3 {
            nearEnd = false
            let y = collection.frame.height - grid.contentSize.height - 120
            grid.contentView.scroll(to: NSPoint(x: 0, y: y))
            grid.reflectScrolledClipView(grid.contentView)
            grid.layoutSubtreeIfNeeded()
            collection.layoutSubtreeIfNeeded()
            XCTAssertTrue(nearEnd)
            let before = grid.contentView.bounds.origin
            let path = try XCTUnwrap(collection.indexPathsForVisibleItems().first)
            let item = try XCTUnwrap(collection.item(at: path))
            let start = total
            total += 50
            grid.appendItems(start..<total)
            grid.layoutSubtreeIfNeeded()
            collection.layoutSubtreeIfNeeded()
            XCTAssertEqual(collection.numberOfItems(inSection: 0), total)
            XCTAssertEqual(grid.contentView.bounds.origin, before)
            XCTAssertTrue(collection.item(at: path) === item)
        }
    }

    @MainActor
    private func waitForPage(_ ready: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(3)
        while !ready() && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(ready())
    }

    @MainActor
    func testFailedPageKeepsPreviousResultsAndWaitsForRetry() async throws {
        _ = NSApplication.shared
        var offsets: [Int] = []
        let controller = GamesViewController(store: ConfigStore(), fetchPage: { _, offset in
            offsets.append(offset)
            if offsets.count == 1 { throw URLError(.timedOut) }
            return SteamCatalogPage(exactResults: [.init(id: 123, name: "Example", image: nil)])
        }, onConfigChanged: {})
        _ = controller.view
        let grid = try XCTUnwrap(controller.posters)
        let collection = try XCTUnwrap(grid.documentView as? NSCollectionView)
        let initial = grid.collectionView(collection, numberOfItemsInSection: 0)
        grid.onNearEnd?()
        try await waitForPage { offsets.count == 1 }
        for _ in 0..<20 { grid.onNearEnd?() }
        await Task.yield()
        XCTAssertEqual(offsets, [0])
        XCTAssertEqual(grid.collectionView(collection, numberOfItemsInSection: 0), initial)
        let buttons = controller.view.subviews.compactMap { $0 as? NSStackView }
            .flatMap(\.arrangedSubviews).compactMap { $0 as? NSButton }
        let retry = try XCTUnwrap(buttons.first { $0.title == "Retry" })
        XCTAssertFalse(retry.isHidden)
        retry.performClick(nil)
        try await waitForPage { grid.collectionView(collection, numberOfItemsInSection: 0) > initial }
        XCTAssertEqual(offsets, [0, 0])
        XCTAssertTrue(retry.isHidden)
    }

    @MainActor
    func testOnePageAtATimeAndLateResultAfterNewSearch() async throws {
        _ = NSApplication.shared
        var calls: [String] = []
        var pending: CheckedContinuation<SteamCatalogPage, Never>?
        let controller = GamesViewController(store: ConfigStore(), fetchPage: { query, offset in
            calls.append("\(query):\(offset)")
            return await withCheckedContinuation { pending = $0 }
        }, onConfigChanged: {})
        _ = controller.view
        let grid = try XCTUnwrap(controller.posters)
        let collection = try XCTUnwrap(grid.documentView as? NSCollectionView)
        for _ in 0..<50 { grid.onNearEnd?() }
        try await waitForPage { pending != nil }
        XCTAssertEqual(calls, [":0"])
        controller.search.searchField.stringValue = "New"
        controller.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification))
        try XCTUnwrap(pending).resume(returning: SteamCatalogPage(exactResults: GamesViewController.featured))
        pending = nil
        try await waitForPage { pending != nil }
        XCTAssertEqual(calls, [":0", "New:0"])
        XCTAssertEqual(grid.collectionView(collection, numberOfItemsInSection: 0), 0)
        try XCTUnwrap(pending).resume(returning: SteamCatalogPage(exactResults: [GamesViewController.featured[0]]))
        try await waitForPage { grid.collectionView(collection, numberOfItemsInSection: 0) == 1 }
        grid.onNearEnd?()
        await Task.yield()
        XCTAssertEqual(calls.count, 2)
    }

    func testVisibleArtworkBatchesAndCachesMetadata() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let log = HubcapRequestLog()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [HubcapMockProtocol.self]
        HubcapMockProtocol.handler = { request in
            let input = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first?.value
            log.append(input ?? "")
            return (200, Data(#"{"response":{"store_items":[{"appid":1,"name":"One"},{"appid":2,"name":"Two"}]}}"#.utf8))
        }
        defer { HubcapMockProtocol.handler = nil }
        let client = SteamStoreClient(artworkDir: root, session: URLSession(configuration: configuration))
        async let first = client.artworkInfo(for: 1)
        async let second = client.artworkInfo(for: 2)
        async let duplicate = client.artworkInfo(for: 1)
        let values = await [first, second, duplicate]
        XCTAssertEqual(values.compactMap { $0?.name }, ["One", "Two", "One"])
        let cached = await client.artworkInfo(for: 2)
        XCTAssertEqual(cached?.name, "Two")
        XCTAssertEqual(log.paths.count, 1)
        XCTAssertTrue(log.paths.first?.contains(#""appid":1"#) == true)
        XCTAssertTrue(log.paths.first?.contains(#""appid":2"#) == true)
    }

    @MainActor
    func testUpdateButtonShape() async throws {
        guard #available(macOS 26, *) else { throw XCTSkip("Requires AppKit capsule support") }
        _ = NSApplication.shared
        let button = makeButton(title: "Check for Updates…", target: nil, action: #selector(NSResponder.cancelOperation(_:)))
        XCTAssertEqual(button.borderShape, .capsule)
    }

    @MainActor
    func testOnlyOnePosterCanHoverAndReloadClearsIt() async throws {
        try checkHover(complete: false)
        try checkHover(complete: true)
    }

    @MainActor
    private func checkHover(complete: Bool) throws {
        _ = NSApplication.shared
        let grid = StorePosterGrid(count: { 2 }) { _ in
            .init(id: nil, name: "Test", detail: "", actionTitle: complete ? "Remove" : "Add",
                  enabled: true, complete: complete, action: {})
        }
        let collection = try XCTUnwrap(grid.documentView as? PosterCollectionView)
        let items = (0...1).map {
            grid.collectionView(collection, itemForRepresentedObjectAt: IndexPath(item: $0, section: 0))
        }
        let symbols = try items.map { item in
            let button = try XCTUnwrap(item.view.subviews.compactMap { $0 as? NSButton }.first { !$0.isHidden })
            return try XCTUnwrap(button.subviews.compactMap { $0 as? GlassSurface }.first?.layer)
        }
        XCTAssertEqual(symbols.map(\.opacity), [0, 0])
        collection.showHover(on: items[0] as? HoverPoster)
        XCTAssertEqual(symbols.map(\.opacity), [1, 0])
        collection.showHover(on: items[1] as? HoverPoster)
        XCTAssertEqual(symbols.map(\.opacity), [0, 1])
        collection.reloadData()
        XCTAssertEqual(symbols.map(\.opacity), [0, 0])
    }

    @MainActor
    func testPosterCursorMotionAndReuse() throws {
        _ = NSApplication.shared
        let button = PosterActionButton(frame: NSRect(x: 0, y: 0, width: 136, height: 204))
        let glass = try XCTUnwrap(button.subviews.compactMap { $0 as? GlassSurface }.first)
        let surface = try XCTUnwrap(glass.layer)
        for added in [false, true] {
            button.configure(.init(id: nil, name: "Game", detail: "", actionTitle: added ? "Remove" : "Add",
                                   enabled: true, complete: added, action: {}))
            XCTAssertEqual(glass.label, added ? "-" : "+")
            XCTAssertEqual(button.posterCursor, NSCursor.pointingHand)
            XCTAssertEqual(surface.opacity, 0)
            button.setHovered(true)
            XCTAssertEqual(surface.opacity, 1)
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                XCTAssertTrue(surface.animation(forKey: "posterScale") is CASpringAnimation)
            }
            button.setHovered(false)
            XCTAssertEqual(surface.opacity, 0)
            button.resetForReuse()
            XCTAssertNil(button.posterCursor)
            XCTAssertNil(surface.animation(forKey: "posterScale"))
            XCTAssertNil(surface.animation(forKey: "posterFade"))
        }
        button.configure(.init(id: nil, name: "Game", detail: "", actionTitle: "Unavailable",
                               enabled: false, complete: false, action: {}))
        XCTAssertNil(button.posterCursor)
    }

    @MainActor
    func testPosterActionAndCompletedState() async throws {
        _ = NSApplication.shared
        var clicks = 0
        let grid = StorePosterGrid(count: { 4 }) { index in
            .init(id: nil, name: "Test", detail: "", actionTitle: index == 0 ? "Add" : "Remove",
                  enabled: index < 2, complete: index == 1, adding: index == 3, action: { clicks += 1 })
        }
        let collection = try XCTUnwrap(grid.documentView as? NSCollectionView)
        for index in 0...3 {
            let item = grid.collectionView(collection,
                                           itemForRepresentedObjectAt: IndexPath(item: index, section: 0))
            item.view.frame = NSRect(x: 0, y: 0, width: 136, height: 253)
            item.viewDidLayout()
            let buttons = item.view.subviews.compactMap { $0 as? NSButton }.filter { !$0.isHidden }
            XCTAssertEqual(buttons.count, 1)
            let button = try XCTUnwrap(buttons.first)
            XCTAssertEqual(button.frame, NSRect(x: 0, y: 0, width: 136, height: 204))
            XCTAssertTrue(button.title.isEmpty)
            XCTAssertEqual(button.isEnabled, index < 2)
            let glass = try XCTUnwrap(button.subviews.compactMap { $0 as? GlassSurface }.first)
            XCTAssertEqual(glass.kind, 8)
            XCTAssertEqual(glass.label, ["+", "-", "", ""][index])
            let spinner = glass.layer?.sublayers?.first { $0.animation(forKey: "adding") != nil }
            XCTAssertEqual(spinner != nil, index == 3)
            let poster = try XCTUnwrap(button as? PosterActionButton)
            XCTAssertEqual(poster.isShowingOverlay, index == 3)
            let gridView = try XCTUnwrap(collection as? PosterCollectionView)
            gridView.showHover(on: try XCTUnwrap(item as? HoverPoster))
            XCTAssertEqual(poster.isShowingOverlay, index != 2)
            gridView.clearHover()
            XCTAssertEqual(poster.isShowingOverlay, index == 3)
            button.performClick(nil)
            XCTAssertEqual(clicks, min(index + 1, 2))
        }
    }
    @MainActor
    func testPosterDragAndCancel() throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 136, height: 253),
                              styleMask: .borderless, backing: .buffered, defer: false)
        var clicks = 0
        var remove = false
        let grid = StorePosterGrid(count: { 1 }) { _ in
            .init(id: nil, name: "Test", detail: "", actionTitle: remove ? "Remove" : "Add",
                  enabled: true, complete: remove, action: { clicks += 1 })
        }
        let collection = try XCTUnwrap(grid.documentView as? NSCollectionView)
        let item = grid.collectionView(collection, itemForRepresentedObjectAt: IndexPath(item: 0, section: 0))
        window.contentView = item.view
        item.viewDidLayout()
        let button = try XCTUnwrap(item.view.subviews.compactMap { $0 as? PosterActionButton }.first)
        func event(_ type: NSEvent.EventType, x: CGFloat = 12) -> NSEvent {
            let point = button.convert(NSPoint(x: x, y: 24), to: nil)
            return NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                      windowNumber: window.windowNumber, context: nil, eventNumber: 0,
                                      clickCount: 1, pressure: 1)!
        }
        for completed in [false, true] {
            remove = completed
            button.configure(.init(id: 1, name: "Test", detail: "", actionTitle: completed ? "Remove" : "Add",
                                   enabled: true, complete: completed, action: {}))
            let baseline = clicks
            button.mouseDown(with: event(.leftMouseDown))
            button.mouseDragged(with: event(.leftMouseDragged, x: 180))
            button.mouseUp(with: event(.leftMouseUp, x: 180))
            XCTAssertEqual(clicks, baseline)
            button.mouseDown(with: event(.leftMouseDown))
            button.mouseDragged(with: event(.leftMouseDragged, x: 180))
            button.setHovered(false)
            button.mouseDragged(with: event(.leftMouseDragged, x: 68))
            button.mouseUp(with: event(.leftMouseUp, x: 68))
            XCTAssertEqual(clicks, baseline + 1)
            button.mouseDown(with: event(.leftMouseDown))
            NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
            button.mouseUp(with: event(.leftMouseUp))
            button.mouseDown(with: event(.leftMouseDown))
            button.configure(.init(id: 2, name: "Other", detail: "", actionTitle: "Remove",
                                   enabled: true, complete: true, action: {}))
            button.mouseUp(with: event(.leftMouseUp))
            XCTAssertEqual(clicks, baseline + 1)
        }
    }

    @MainActor
    func testImportOpensFromAnchorAboveOrBelow() throws {
        _ = NSApplication.shared
        final class Flipped: NSView { override var isFlipped: Bool { true } }
        let frame = NSRect(x: 0, y: 0, width: 920, height: 740)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        for root in [NSView(frame: frame), Flipped(frame: frame)] {
            window.contentView = root
            let anchor = NSView()
            root.addSubview(anchor)
            let popup = GlassPopover()
            let controller = ImportViewController(store: ConfigStore(), onConfigChanged: {})
            popup.contentViewController = controller
            for point in [NSPoint(x: 16, y: 680), NSPoint(x: 845, y: 12)] {
                anchor.frame = NSRect(origin: point, size: NSSize(width: 34, height: 34))
                popup.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
                defer { popup.close() }
                let host = try XCTUnwrap(controller.view.superview)
                let glass = try XCTUnwrap(host.subviews.compactMap { $0 as? GlassSurface }.first)
                let target = NSPoint(x: anchor.frame.midX, y: anchor.frame.midY)
                XCTAssertEqual(glass.cursor, glass.convert(target, from: root))
                let layer = try XCTUnwrap(host.layer)
                if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                    XCTAssertNil(layer.animation(forKey: "openFromImportButton"))
                    continue
                }
                let move = try XCTUnwrap(layer.animation(forKey: "openFromImportButton") as? CASpringAnimation)
                let scale = try XCTUnwrap(layer.animation(forKey: "open") as? CASpringAnimation)
                let start = try XCTUnwrap((move.fromValue as? NSValue)?.pointValue)
                let factor = try XCTUnwrap((scale.fromValue as? NSNumber)?.doubleValue)
                XCTAssertEqual(move.duration, scale.duration)
                XCTAssertEqual(start.x + (target.x - layer.position.x) * factor, target.x, accuracy: 0.01)
                XCTAssertEqual(start.y + (target.y - layer.position.y) * factor, target.y, accuracy: 0.01)
            }
        }
    }

}

final class GalleryActionTests: XCTestCase {
    @MainActor
    func testGalleryPlacementUsesScreenNotWindow() {
        let screen = NSRect(x:-1600,y:32,width:1600,height:900)
        let size = NSSize(width:226,height:260)
        let poster = NSRect(x:-690,y:300,width:160,height:244)
        let right = GlassPopover.galleryFrame(target:poster,size:size,screen:screen)
        XCTAssertEqual(right.minX,poster.maxX+8)
        XCTAssertEqual(right.midY,poster.midY)
        let edge = poster.offsetBy(dx:492,dy:-256)
        let left = GlassPopover.galleryFrame(target:edge,size:size,screen:screen)
        XCTAssertEqual(left.maxX,edge.minX-8)
        XCTAssertTrue(screen.contains(left))
    }

    @MainActor
    func testPickerCloseKeepsButtonDrawable() throws {
        _ = NSApplication.shared
        let host = NSWindow(contentRect:NSRect(x:0,y:0,width:420,height:250),
                            styleMask:.borderless,backing:.buffered,defer:false)
        let root = try XCTUnwrap(host.contentView)
        let picker = GlassPicker(frame:NSRect(x:120,y:110,width:116,height:29))
        picker.addItems(withTitles:["First","Second"])
        picker.selectItem(at:1)
        root.addSubview(picker)
        root.layoutSubtreeIfNeeded()
        let frame = picker.surface.frame
        for _ in 0..<3 {
            picker.performClick(nil)
            XCTAssertTrue(picker.surface.superview === picker)
            XCTAssertEqual(picker.surface.frame,frame)
            XCTAssertTrue(root.subviews.contains { ($0 as? GlassSurface)?.menuOpen == true })
            picker.cancelOperation(nil)
            XCTAssertEqual(picker.indexOfSelectedItem,1)
            XCTAssertTrue(picker.surface.superview === picker)
            XCTAssertEqual(picker.surface.frame,frame)
            XCTAssertEqual(picker.focusRingType,.none)
            XCTAssertFalse(root.subviews.contains { $0 is GlassSurface })
        }
    }

    @MainActor
    func testPickerOpeningDragAndCancellation() throws {
        _ = NSApplication.shared
        let host = NSWindow(contentRect:NSRect(x:0,y:0,width:280,height:200),
                            styleMask:.borderless,backing:.buffered,defer:false)
        let menu = GlassSurface(frame:NSRect(x:0,y:0,width:280,height:200))
        menu.kind = 6
        menu.anchor = NSRect(x:70,y:86,width:140,height:28)
        menu.choices(["First","Second"])
        menu.value = 1
        host.contentView = menu
        menu.paint()
        func mouse(_ type:NSEvent.EventType, _ y:CGFloat) -> NSEvent? {
            NSEvent.mouseEvent(with:type,location:NSPoint(x:130,y:y),modifierFlags:[],timestamp:0,
                               windowNumber:host.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1)
        }
        menu.input(mouse(.leftMouseDown,100),1)
        XCTAssertTrue(menu.menuOpen)
        menu.input(mouse(.leftMouseDragged,76),0)
        XCTAssertEqual(menu.input(mouse(.leftMouseUp,76),2),2)
        XCTAssertFalse(menu.menuOpen)
        XCTAssertEqual(menu.value,2)
        menu.input(mouse(.leftMouseDown,100),1)
        menu.input(mouse(.leftMouseUp,100),2)
        XCTAssertTrue(menu.menuOpen)
        menu.input(nil,3)
        XCTAssertFalse(menu.menuOpen)
        XCTAssertEqual(menu.value,2)
    }

    @MainActor
    func testGalleryMenusAndTargets() async throws {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ConfigStore(configFile: folder.appendingPathComponent("config.yaml"), backupDir: folder)
        let list = AppCardListView(store: store)
        var edits: [GameEditor.Kind] = []
        var targets: [Int] = []
        list.onEdit = { targets.append($0); edits.append($1) }
        list.onFixes = { targets.append($0) }
        let host = NSWindow(contentRect:NSRect(x:0,y:0,width:226,height:260),
                            styleMask:.borderless,backing:.buffered,defer:false)
        for index in 0..<3 {
            let actions = GalleryActionsController(list:list,appID:123)
            let menu = try XCTUnwrap(actions.view as? GlassSurface)
            host.contentView = menu
            menu.paint()
            XCTAssertEqual(menu.menuLabels, ["Display achievements", "OnlineFix", "Fix the game",
                                            "Copy AppID", "View in Store", "Remove"])
            let point = NSPoint(x:84,y:204-34*index)
            func mouse(_ type:NSEvent.EventType) -> NSEvent? {
                NSEvent.mouseEvent(with:type,location:point,modifierFlags:[],timestamp:0,
                                   windowNumber:host.windowNumber,context:nil,eventNumber:0,clickCount:1,pressure:1)
            }
            menu.input(mouse(.leftMouseDown),1)
            XCTAssertTrue(menu.menuOpen)
            let result = Int(menu.input(mouse(.leftMouseUp),2))
            XCTAssertEqual(result,index+1)
            XCTAssertFalse(menu.menuOpen)
            actions.choose(result-1)
        }
        XCTAssertEqual(edits, [.achievements, .onlineFix])
        XCTAssertEqual(targets, [123, 123, 123])
    }
}

final class BannerPreviewTests: XCTestCase {
    @MainActor
    private func checkPreview(_ grid: PosterCollectionView, initial: Int, next: Int) async throws {
        let header = try XCTUnwrap(grid.subviews.compactMap { $0 as? GalleryHeader }.first)
        header.loadHero = { _ in nil }
        func shows(_ id: Int) -> Bool {
            header.subviews.compactMap { $0 as? NSTextField }.contains {
                !$0.isHidden && $0.stringValue.hasPrefix("App ID \(id)")
            }
        }
        let item = try XCTUnwrap(grid.dataSource?.collectionView(grid,
            itemForRepresentedObjectAt: IndexPath(item: 1, section: 0)) as? HoverPoster)
        XCTAssertTrue(shows(initial))
        grid.showHover(on: item, at: 1)
        grid.clearHover()
        try await Task.sleep(for: .milliseconds(140))
        XCTAssertTrue(shows(initial))
        grid.showHover(on: item, at: 1)
        try await Task.sleep(for: .milliseconds(180))
        XCTAssertTrue(shows(next))
        XCTAssertTrue(grid.selectionIndexPaths.isEmpty)
        grid.clearHover()
        XCTAssertTrue(shows(next))
        grid.reloadData()
        XCTAssertTrue(shows(next))
    }

    @MainActor
    func testStoreBannerStaysAfterExit() async throws {
        _ = NSApplication.shared
        let store = StorePosterGrid(count: { 2 }) { index in
            .init(id: 101 + index, name: "Game \(index)", detail: "", actionTitle: "Add",
                  enabled: true, complete: false, action: {})
        }
        store.reloadData()
        try await checkPreview(XCTUnwrap(store.documentView as? PosterCollectionView), initial: 101, next: 102)
    }

    @MainActor
    func testInstalledPreviewPreservesSelection() async throws {
        _ = NSApplication.shared
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = ConfigStore(configFile: folder.appendingPathComponent("config.yaml"), backupDir: folder)
        try store.mutate { $0.apps = [101, 102] }
        let gallery = LibraryGallery(list: AppCardListView(store: store))
        let scroll = try XCTUnwrap(gallery.subviews.compactMap { $0 as? NSScrollView }.first)
        try await checkPreview(XCTUnwrap(scroll.documentView as? PosterCollectionView), initial: 102, next: 101)
        XCTAssertEqual(gallery.currentID, 102)
    }

    @MainActor
    func testBannerKeepsCaptionUntilReadyAndDropsObsoleteLoads() async throws {
        _ = NSApplication.shared
        let header = GalleryHeader()
        var waiting: [Int: CheckedContinuation<CGImage?, Never>] = [:]
        header.loadHero = { id in
            await withCheckedContinuation { waiting[id] = $0 }
        }
        func show(_ id: Int) async {
            header.updateStore(id: id, name: "Game \(id)", bannerCount: 3, all: false, searching: false)
            await Task.yield()
        }
        func hasTitle(_ id: Int) -> Bool {
            header.subviews.compactMap { $0 as? NSTextField }.contains { $0.stringValue == "Game \(id)" }
        }
        await show(901)
        try XCTUnwrap(waiting.removeValue(forKey: 901)).resume(returning: nil)
        await Task.yield()
        await show(902)
        await show(903)
        XCTAssertTrue(hasTitle(901))
        try XCTUnwrap(waiting.removeValue(forKey: 903)).resume(returning: nil)
        await Task.yield()
        XCTAssertTrue(hasTitle(903))
        try XCTUnwrap(waiting.removeValue(forKey: 902)).resume(returning: nil)
        await Task.yield()
        XCTAssertTrue(hasTitle(903))
    }

    @MainActor
    func testStorePickerRevealAndReducedMotion() throws {
        _ = NSApplication.shared
        // Both segments now live in the Metal overlay, driven by this same
        // progress value for the label fade, scale and translation.
        let progress = GlassChromeView.providerProgress
        XCTAssertEqual(progress(0, false), 0)
        XCTAssertEqual(progress(0.19, false), 0.875, accuracy: 0.001)
        XCTAssertLessThan(progress(0.36, false), 1)
        XCTAssertEqual(progress(0.38, false), 1)
        XCTAssertEqual(progress(0, true), 1)
        XCTAssertEqual(progress(0.19, true), 1)
    }
}
