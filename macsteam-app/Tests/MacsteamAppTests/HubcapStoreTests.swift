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
            .init(id: nil, name: "Test", detail: "", actionTitle: complete ? "Added" : "Add",
                  enabled: !complete, complete: complete, action: {})
        }
        let collection = try XCTUnwrap(grid.documentView as? PosterCollectionView)
        let items = (0...1).map {
            grid.collectionView(collection, itemForRepresentedObjectAt: IndexPath(item: $0, section: 0))
        }
        let symbols = try items.map { item in
            let button = try XCTUnwrap(item.view.subviews.compactMap { $0 as? NSButton }.first { !$0.isHidden })
            return try XCTUnwrap(button.layer?.sublayers?.last)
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
        let symbol = try XCTUnwrap(button.layer?.sublayers?.last)
        for added in [false, true] {
            button.configure(.init(id: nil, name: "Game", detail: "", actionTitle: added ? "Added" : "Add",
                                   enabled: !added, complete: added, action: {}))
            XCTAssertEqual(button.posterCursor, NSCursor.pointingHand)
            XCTAssertEqual(symbol.opacity, 0)
            button.setHovered(true)
            XCTAssertEqual(symbol.opacity, 1)
            if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                XCTAssertTrue(symbol.animation(forKey: "posterScale") is CASpringAnimation)
            }
            button.highlight(true)
            XCTAssertEqual(symbol.transform.m11, added ? 1 : 0.89, accuracy: 0.001)
            button.highlight(false)
            XCTAssertEqual(symbol.transform.m11, 1, accuracy: 0.001)
            button.setHovered(false)
            XCTAssertEqual(symbol.opacity, 0)
            button.resetForReuse()
            XCTAssertNil(button.posterCursor)
            XCTAssertNil(symbol.animation(forKey: "posterScale"))
            XCTAssertNil(symbol.animation(forKey: "posterFade"))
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
            .init(id: nil, name: "Test", detail: "", actionTitle: index == 0 ? "Add" : "Added",
                  enabled: index == 0, complete: index == 1, adding: index == 3, action: { clicks += 1 })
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
            XCTAssertEqual(button.isEnabled, index == 0)
            let symbol = try XCTUnwrap(button.layer?.sublayers?.last)
            XCTAssertEqual(symbol.borderWidth, 0)
            XCTAssertEqual(symbol.backgroundColor, NSColor.clear.cgColor)
            XCTAssertEqual(button.subviews.compactMap { $0 as? GlassSurface }.first?.kind, 8)
            if index == 2 {
                XCTAssertNil(symbol.sublayers?.first)
            } else {
                let mark = try XCTUnwrap(symbol.sublayers?.first as? CAShapeLayer)
                XCTAssertEqual(mark.strokeColor, NSColor.white.cgColor)
                let path = try XCTUnwrap(mark.path)
                XCTAssertEqual(mark.animation(forKey: "adding") != nil, index == 3)
                if index == 0 { XCTAssertEqual(path.boundingBox.height, 24) }
                if index == 1 { XCTAssertEqual(path.boundingBox.height, 0) }
            }
            XCTAssertEqual(symbol.opacity, index == 3 ? 1 : 0)
            let tint = try XCTUnwrap(symbol.superlayer?.sublayers?.dropLast().last)
            XCTAssertEqual(tint.opacity, symbol.opacity)
            XCTAssertEqual(symbol.cornerRadius, 26)
            let gridView = try XCTUnwrap(collection as? PosterCollectionView)
            gridView.showHover(on: try XCTUnwrap(item as? HoverPoster))
            XCTAssertEqual(symbol.opacity, index == 2 ? 0 : 1)
            XCTAssertEqual(tint.opacity, symbol.opacity)
            gridView.clearHover()
            XCTAssertEqual(symbol.opacity, index == 3 ? 1 : 0)
            XCTAssertEqual(tint.opacity, symbol.opacity)
            button.performClick(nil)
            XCTAssertEqual(clicks, 1)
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
