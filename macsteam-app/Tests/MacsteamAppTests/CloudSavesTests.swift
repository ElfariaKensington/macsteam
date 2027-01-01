import AppKit
@preconcurrency import ScreenCaptureKit
@testable import CloudRedirectKit
import XCTest
@testable import MacsteamApp

@MainActor final class CloudSavesTests: XCTestCase {
    private var root: URL!
    private var data: URL!
    private var host: NSWindow!
    private var pane: CloudSavesViewController!
    private var backend: BackendStore!

    override func setUp() async throws {
        _ = NSApplication.shared
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        data = root.appendingPathComponent("CloudRedirect")
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let steam = root.appendingPathComponent("Steam")
        try FileManager.default.createDirectory(at: steam.appendingPathComponent("config"), withIntermediateDirectories: true)
        try #""users" { "76561197960265729" { "MostRecent" "1" "PersonaName" "Player" } }"#
            .write(to: steam.appendingPathComponent("config/loginusers.vdf"), atomically: true, encoding: .utf8)
        try #"{"provider":"local","apps":[620],"enabled":true,"retained":42}"#
            .write(to: data.appendingPathComponent("config.json"), atomically: true, encoding: .utf8)
        backend = BackendStore(startup: false, onDemand: true, environment: [
            "CLOUDREDIRECT_CONFIG_HOME": root.path, "CLOUDREDIRECT_STEAM_HOME": steam.path
        ])
        try await backend.loadPreferences(checkRuntime: false)
        backend.deploy = ["slssteamInstalled": true, "alreadyDeployed": false, "needsRepair": false, "updateAvailable": false]
        pane = CloudSavesViewController(backend: backend, autoLoad: false)
        host = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 836, height: 614),
                        styleMask: .borderless, backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        host.contentViewController = pane
        resize(836, 614)
    }

    override func tearDown() async throws {
        host?.contentViewController = nil
        host?.close()
        host = nil
        pane = nil
        backend = nil
        if let root { try FileManager.default.removeItem(at: root) }
    }

    private func resize(_ width: CGFloat, _ height: CGFloat) {
        host.setContentSize(NSSize(width: width, height: height))
        pane.view.layoutSubtreeIfNeeded()
        pane.scroll.documentView?.layoutSubtreeIfNeeded()
    }

    private func tree(_ view: NSView) -> [NSView] {
        guard !view.isHidden else { return [] }
        return [view] + view.subviews.flatMap(tree)
    }

    private func item<T: NSView>(_ id: String, _ type: T.Type) throws -> T {
        try XCTUnwrap(tree(pane.view).first { $0.identifier?.rawValue == "cloud." + id } as? T, id)
    }

    private func waitForOperation() async throws {
        for _ in 0..<400 where pane.busy { try await Task.sleep(for: .milliseconds(15)) }
        XCTAssertFalse(pane.busy)
        pane.view.layoutSubtreeIfNeeded()
    }

    private func click(_ id: String) async throws {
        let button = try item(id, NSButton.self)
        XCTAssertTrue(button.isEnabled, id)
        XCTAssertTrue(button.sendAction(button.action, to: button.target))
        try await waitForOperation()
    }

    private func choose(_ section: CloudSection) async throws {
        pane.select(section)
        try await waitForOperation()
        XCTAssertEqual(pane.section, section)
        XCTAssertNil(pane.tool)
        XCTAssertFalse(tree(pane.view).contains { $0.identifier?.rawValue == "cloud.back" })
    }

    private func checkLayout(file: StaticString = #filePath, line: UInt = #line) throws {
        let document = try XCTUnwrap(pane.scroll.documentView)
        let rows = tree(document).compactMap { $0 as? SettingRow }
        XCTAssertFalse(rows.isEmpty, file: file, line: line)
        XCTAssertGreaterThan(document.bounds.height, 80, file: file, line: line)
        XCTAssertEqual(document.bounds.width, pane.scroll.contentView.bounds.width, accuracy: 1, file: file, line: line)
        for row in rows {
            let frame = row.convert(row.bounds, to: document)
            XCTAssertGreaterThanOrEqual(frame.minX, -1, file: file, line: line)
            XCTAssertLessThanOrEqual(frame.maxX, document.bounds.maxX + 1, file: file, line: line)
            XCTAssertGreaterThan(frame.width, 370, file: file, line: line)
            let control = row.control.convert(row.control.bounds, to: row)
            XCTAssertGreaterThanOrEqual(control.minY, -1, file: file, line: line)
            XCTAssertLessThanOrEqual(control.maxY, row.bounds.maxY + 1, file: file, line: line)
            for field in tree(row).compactMap({ $0 as? NSTextField }) where !field.isDescendant(of: row.control) && !field.isHidden {
                let text = field.convert(field.bounds, to: row)
                XCTAssertLessThanOrEqual(text.maxX + 14, control.minX + 1, field.stringValue, file: file, line: line)
                XCTAssertGreaterThan(text.width, 0, field.stringValue, file: file, line: line)
            }
        }
        for card in tree(document).compactMap({ $0 as? SettingsCard }) {
            let frames = card.subviews.compactMap { ($0 as? SettingRow)?.frame }.sorted { $0.minY < $1.minY }
            for (a, b) in zip(frames, frames.dropFirst()) { XCTAssertLessThanOrEqual(a.maxY, b.minY, file: file, line: line) }
        }
    }

    func testNarrowWideAppearanceAndReturn() async throws {
        XCTAssertEqual(pane.section, .overview)
        for width in [480.0, 836.0, 1160.0] {
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                host.appearance = NSAppearance(named: appearance)
                resize(width, width == 480 ? 428 : 614)
                try checkLayout()
                for section in CloudSection.allCases.dropFirst() {
                    try await choose(section)
                    try checkLayout()
                    try await choose(.overview)
                    XCTAssertEqual(pane.section, .overview)
                }
            }
        }
    }

    func testInstallOnlyAppearsWhenNeededOrChanged() async throws {
        // 1. Not installed -> Install button shown prominently.
        backend.deploy = ["slssteamInstalled": true, "alreadyDeployed": false, "needsRepair": false, "updateAvailable": false]
        pane.render()
        XCTAssertEqual(try item("install", NSButton.self).title, "Install…")
        XCTAssertFalse(tree(pane.view).contains { $0.identifier?.rawValue == "cloud.statusStrip" })

        // 2. Installed and up to date -> NO Install/Update/Repair button, quiet status strip shown.
        backend.deploy = ["slssteamInstalled": true, "alreadyDeployed": true, "needsRepair": false, "updateAvailable": false, "statusMessage": "CloudRedirect is active."]
        pane.render()
        XCTAssertFalse(tree(pane.view).contains { $0.identifier?.rawValue == "cloud.install" })
        XCTAssertFalse(tree(pane.view).contains { $0.identifier?.rawValue == "cloud.remove" })
        XCTAssertTrue(tree(pane.view).contains { $0.identifier?.rawValue == "cloud.statusStrip" })
        // Remove is tucked cleanly into Settings when installed.
        try await choose(.settings)
        XCTAssertNotNil(try item("remove", NSButton.self))
        try await choose(.overview)

        // 3. Actual runtime update available -> Update button appears.
        backend.deploy = ["slssteamInstalled": true, "alreadyDeployed": true, "needsRepair": false, "updateAvailable": true]
        pane.render()
        XCTAssertEqual(try item("install", NSButton.self).title, "Update…")

        // 4. Repair needed -> Repair button appears.
        backend.deploy = ["slssteamInstalled": true, "alreadyDeployed": true, "needsRepair": true, "updateAvailable": false]
        pane.render()
        XCTAssertEqual(try item("install", NSButton.self).title, "Repair…")

        // 5. Steam missing -> warning strip without an install button.
        backend.deploy = ["slssteamInstalled": false, "alreadyDeployed": false, "needsRepair": false, "updateAvailable": false]
        pane.render()
        XCTAssertFalse(tree(pane.view).contains { $0.identifier?.rawValue == "cloud.install" })
        XCTAssertTrue(tree(pane.view).contains { $0.identifier?.rawValue == "cloud.statusStrip" })
    }

    func testPickerClosesWithoutChangesAndSwitchSaves() async throws {
        let picker = try item("location", GlassPicker.self)
        for _ in 0..<3 {
            picker.performClick(nil)
            XCTAssertTrue(pane.view.subviews.contains { ($0 as? GlassSurface)?.menuOpen == true })
            picker.cancelOperation(nil)
            XCTAssertFalse(pane.view.subviews.contains { $0 is GlassSurface })
            XCTAssertEqual(backend.currentProvider, "local")
        }
        let redirect = try item("redirect", GlassSwitch.self)
        XCTAssertEqual(redirect.state, .on)
        redirect.state = .off
        try await click("redirect")
        XCTAssertFalse(backend.isRedirecting)
        try await choose(.settings)
        let field = try item("ids", NSTextField.self)
        field.stringValue = "620, 620, 240"
        try await click("saveIDs")
        XCTAssertEqual(backend.selectedAppIDs, "240, 620")
        XCTAssertEqual(try item("ids", NSTextField.self).stringValue, "240, 620")
        try item("ids", NSTextField.self).stringValue = "invalid"
        try await click("saveIDs")
        XCTAssertEqual(try item("ids", NSTextField.self).stringValue, "invalid")
        XCTAssertEqual(backend.selectedAppIDs, "240, 620")
        let config = try JSONSerialization.jsonObject(with: Data(contentsOf: data.appendingPathComponent("config.json"))) as? [String: Any]
        XCTAssertEqual(config?["retained"] as? Int, 42)
        try await choose(.overview)
        XCTAssertEqual(pane.section, .overview)
    }

    func testLocalLibraryPaginationBackupAndReturn() async throws {
        for id in 620...630 {
            let folder = data.appendingPathComponent("storage/1/\(id)/blobs")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("sample".utf8).write(to: folder.appendingPathComponent("save.bin"))
        }
        XCTAssertTrue(backend.games.isEmpty)
        try await choose(.saves)
        XCTAssertEqual(backend.games.count, 11)
        try await click("next")
        let row = try item("game.630", SettingRow.self)
        XCTAssertTrue(try item("backup.630", GlassButton.self).isDescendant(of: row))
        XCTAssertTrue(try item("more.630", GlassButton.self).isDescendant(of: row))
        XCTAssertFalse(tree(pane.view).contains { $0.identifier?.rawValue == "cloud.files.630" })
        try await click("backup.630")
        XCTAssertEqual(backend.backups.count, 1)
        XCTAssertEqual(pane.section, .saves)
        XCTAssertEqual(pane.listOffset, 8)
        XCTAssertNotNil(try item("game.630", SettingRow.self))
        // Backup appears immediately inline on the same Saves tab.
        XCTAssertNotNil(try item("restore.0", NSButton.self))
        try checkLayout()
        try await click("previous")
        try await choose(.overview)
        XCTAssertEqual(pane.section, .overview)
    }

    func testSidebarKeyboardOrder() throws {
        let chrome = GlassChromeView(frame: NSRect(x: 0, y: 0, width: 1040, height: 666))
        var selected: [MainViewController.Item] = []
        chrome.onSelect = { selected.append($0) }
        for key: UInt16 in [125, 125, 125, 126, 126, 126] {
            let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                timestamp: 0, windowNumber: host.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "",
                isARepeat: false, keyCode: key))
            chrome.keyDown(with: event)
        }
        XCTAssertEqual(selected, [.cloud, .steam, .config(.settings), .steam, .cloud, .config(.apps)])
        XCTAssertEqual(chrome.visibleDestinations.map(\.row), [1, 2, 5, 6])
    }

    private func pointer(_ type: NSEvent.EventType, view: NSView, point: NSPoint) throws -> NSEvent {
        try XCTUnwrap(NSEvent.mouseEvent(with: type, location: view.convert(point, to: nil), modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: host.windowNumber, context: nil,
            eventNumber: 1, clickCount: 1, pressure: 1))
    }

    func testPressDragCancelAndToggle() async throws {
        let control = try item("redirect", GlassSwitch.self)
        let center = NSPoint(x: control.bounds.midX, y: control.bounds.midY)
        let outside = NSPoint(x: -60, y: -50)
        control.mouseDown(with: try pointer(.leftMouseDown, view: control, point: center))
        control.cancelOperation(nil)
        control.mouseUp(with: try pointer(.leftMouseUp, view: control, point: outside))
        XCTAssertTrue(backend.isRedirecting)
        XCTAssertFalse(pane.busy)
        control.mouseDown(with: try pointer(.leftMouseDown, view: control, point: center))
        control.mouseUp(with: try pointer(.leftMouseUp, view: control, point: center))
        try await waitForOperation()
        XCTAssertFalse(backend.isRedirecting)
        try await choose(.settings)
        try item("ids", NSTextField.self).stringValue = "240"
        let save = try item("saveIDs", GlassButton.self)
        let buttonCenter = NSPoint(x: save.bounds.midX, y: save.bounds.midY)
        save.mouseDown(with: try pointer(.leftMouseDown, view: save, point: buttonCenter))
        save.mouseDragged(with: try pointer(.leftMouseDragged, view: save, point: outside))
        save.mouseUp(with: try pointer(.leftMouseUp, view: save, point: outside))
        XCTAssertFalse(pane.busy)
        XCTAssertEqual(backend.selectedAppIDs, "620")
        save.mouseDown(with: try pointer(.leftMouseDown, view: save, point: buttonCenter))
        save.mouseUp(with: try pointer(.leftMouseUp, view: save, point: buttonCenter))
        try await waitForOperation()
        XCTAssertEqual(backend.selectedAppIDs, "240")
        pane.cancelOperation(nil)
        XCTAssertEqual(pane.section, .settings)
    }

    func testProviderSelectionAndMigrationGuardWithoutConnecting() async throws {
        for (index, kind) in [(2, "gdrive"), (3, "onedrive"), (4, "r2"), (5, "s3"), (0, "local")] {
            let picker = try item("location", GlassPicker.self)
            picker.selectItem(at: index)
            try await click("location")
            XCTAssertEqual(backend.currentProvider, kind)
            XCTAssertTrue(backend.games.isEmpty)
            XCTAssertEqual(try item("location", GlassPicker.self).indexOfSelectedItem, index)
            try checkLayout()
        }
        let sheet = CloudToolSheet(tool: .transfer, backend: backend)
        sheet.view.layoutSubtreeIfNeeded()
        let controls = tree(sheet.view)
        let from = try XCTUnwrap(controls.first { $0.identifier?.rawValue == "cloud.from" } as? GlassPicker)
        let to = try XCTUnwrap(controls.first { $0.identifier?.rawValue == "cloud.to" } as? GlassPicker)
        to.selectItem(at: from.indexOfSelectedItem)
        XCTAssertTrue(to.sendAction(to.action, to: to.target))
        let scan = try XCTUnwrap(tree(sheet.view).first { $0.identifier?.rawValue == "cloud.scan" } as? NSButton)
        XCTAssertFalse(scan.isEnabled)
        XCTAssertEqual(pane.section, .overview)
        XCTAssertEqual(backend.currentProvider, "local")
    }

    func testCancelLongReadAndResume() async throws {
        pane.run("Reading…", cancellable: true) { _ in try await Task.sleep(for: .seconds(10)) }
        XCTAssertTrue(pane.busy)
        XCTAssertFalse(try item("redirect", NSButton.self).isEnabled)
        try await Task.sleep(for: .milliseconds(10))
        try await click("cancel")
        XCTAssertEqual(pane.feedback, "Cancelled.")
        try await choose(.settings)
        XCTAssertEqual(pane.section, .settings)
        try await choose(.overview)
    }

    func testSettingsConflictAndRecovery() async throws {
        let config = data.appendingPathComponent("config.json")
        try #"{"provider":"local","enabled":false,"apps":[240],"retained":151}"#
            .write(to: config, atomically: true, encoding: .utf8)
        try await choose(.settings)
        try item("ids", NSTextField.self).stringValue = "700"
        try await click("saveIDs")
        XCTAssertTrue(pane.feedback.contains("Refresh"))
        XCTAssertEqual(backend.selectedAppIDs, "620")
        XCTAssertTrue(try String(contentsOf: config, encoding: .utf8).contains("151"))
        XCTAssertTrue(try item("retrySettings", NSButton.self).isEnabled)
    }

    func testScrollAndKeyboardReturn() async throws {
        resize(480, 428)
        try await choose(.settings)
        try item("ids", NSTextField.self).stringValue = "11, 12"
        pane.scroll.contentView.scroll(to: NSPoint(x: 0, y: 130))
        pane.scroll.reflectScrolledClipView(pane.scroll.contentView)
        let initial = pane.scroll.contentView.bounds.minY
        XCTAssertGreaterThan(initial, 0)
        try await choose(.saves)
        XCTAssertEqual(pane.scroll.contentView.bounds.minY, 0, accuracy: 1)
        try await choose(.settings)
        XCTAssertEqual(pane.scroll.contentView.bounds.minY, initial, accuracy: 1)
        XCTAssertEqual(try item("ids", NSTextField.self).stringValue, "11, 12")
        XCTAssertEqual(backend.selectedAppIDs, "620")
        pane.cancelOperation(nil)
        XCTAssertEqual(pane.section, .settings)
    }

    func testLastSelectionWinsWhileReadingAndWriting() async throws {
        pane.run("Reading…", cancellable: true) { owner in
            try await Task.sleep(for: .seconds(8))
            owner.credentialValues["bucket"] = "stale"
        }
        pane.select(.saves)
        pane.select(.settings)
        try await waitForOperation()
        XCTAssertEqual(pane.section, .settings)
        XCTAssertEqual(pane.feedback, "")
        var completed = false
        pane.run("Saving…") { _ in
            try await Task.sleep(for: .milliseconds(45))
            completed = true
        }
        pane.select(.overview)
        pane.select(.saves)
        try await waitForOperation()
        XCTAssertTrue(completed)
        XCTAssertEqual(pane.section, .saves)
        try await choose(.overview)
        XCTAssertEqual(pane.section, .overview)
    }

    func testPrimaryActionsFollowContextAndDoNotClaimReturn() async throws {
        func primary(_ view: NSView) -> [String] {
            let buttons = tree(view).compactMap { $0 as? GlassButton }.filter { $0.bezelColor != nil }
            XCTAssertTrue(buttons.allSatisfy { $0.isEnabled && $0.keyEquivalent != "\r" })
            return buttons.compactMap { $0.identifier?.rawValue }
        }
        // When install is needed, Install is the single primary action.
        XCTAssertEqual(primary(pane.view), ["cloud.install"])
        // Once installed and up to date, provider actions take primary focus directly inline.
        backend.deploy["alreadyDeployed"] = true
        backend.native.config["provider"] = "gdrive"
        backend.native.publish()
        pane.render()
        XCTAssertEqual(primary(pane.view), ["cloud.connect"])
        backend.native.authenticated = true
        backend.native.publish()
        pane.render()
        XCTAssertEqual(primary(pane.view), ["cloud.test"])
        backend.native.config["provider"] = "s3"
        backend.native.publish()
        pane.render()
        XCTAssertEqual(primary(pane.view), ["cloud.saveCredentials"])
        backend.deploy["needsRepair"] = true
        pane.render()
        XCTAssertEqual(primary(pane.view), ["cloud.install"])
        try await choose(.settings)
        XCTAssertEqual(primary(pane.view), ["cloud.saveIDs"])
        XCTAssertNil(try item("remove", GlassButton.self).bezelColor)
        let sheet = CloudToolSheet(tool: .transfer, backend: backend)
        XCTAssertEqual(primary(sheet.view), ["cloud.scan"])
        backend.migrationScanned = true
        backend.migrationApps = [["appId": 620]]
        sheet.content.scannedSource = sheet.content.migrationSource
        sheet.content.render()
        XCTAssertEqual(primary(sheet.view), ["cloud.copy"])
        sheet.content.migrationDestination = sheet.content.migrationSource
        sheet.content.render()
        XCTAssertTrue(primary(sheet.view).isEmpty)
    }

    func testInitialReadCanResumeAtRequestedSection() async throws {
        let config = data.appendingPathComponent("config.json")
        let good = try Data(contentsOf: config)
        try Data("{".utf8).write(to: config)
        let other = BackendStore(startup: false, onDemand: true, environment: [
            "CLOUDREDIRECT_CONFIG_HOME": root.path, "CLOUDREDIRECT_STEAM_HOME": root.appendingPathComponent("Steam").path
        ])
        let initial = CloudSavesViewController(backend: other)
        initial.select(.settings)
        for _ in 0..<120 where initial.busy { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertFalse(initial.busy)
        XCTAssertFalse(initial.feedback.isEmpty)
        let retry = try XCTUnwrap(tree(initial.view).first { $0.identifier?.rawValue == "cloud.retry" } as? NSButton)
        try good.write(to: config)
        XCTAssertTrue(retry.sendAction(retry.action, to: retry.target))
        for _ in 0..<400 where initial.busy { try await Task.sleep(for: .milliseconds(15)) }
        XCTAssertFalse(initial.busy)
        XCTAssertEqual(initial.section, .settings)
        XCTAssertEqual(initial.idsField?.stringValue, "620")
    }

    func testTransferCannotBeDismissedWhileCopying() async throws {
        let sheet = CloudToolSheet(tool: .transfer, backend: backend)
        sheet.view.layoutSubtreeIfNeeded()
        let done = try XCTUnwrap(tree(sheet.view).first { $0.identifier?.rawValue == "cloud.done" } as? NSButton)
        var finished = false
        var dismissed = false
        sheet.content.onFinish = { dismissed = true }
        sheet.content.run("Transferring…", cancellable: true) { _ in
            try await Task.sleep(for: .milliseconds(55))
            finished = true
        }
        XCTAssertFalse(done.isEnabled)
        sheet.content.cancelOperation(nil)
        XCTAssertFalse(dismissed)
        for _ in 0..<100 where sheet.content.busy { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(finished)
        XCTAssertTrue(done.isEnabled)
        sheet.content.cancelOperation(nil)
        XCTAssertTrue(dismissed)
        XCTAssertEqual(pane.section, .overview)
    }

    func testConnectionControlsStayDirectlyInlineWithNoManageStep() async throws {
        for provider in ["s3", "r2", "gdrive", "onedrive"] {
            backend.native.config["provider"] = provider
            backend.native.publish()
            pane.credentialValues = ["bucket": "fixture"]
            pane.render()
            for width in [480.0, 836.0] {
                resize(width, 428)
                try checkLayout()
                XCTAssertFalse(tree(pane.view).contains { $0.identifier?.rawValue == "cloud.provider" })
                XCTAssertNotNil(try item("location", GlassPicker.self))
                XCTAssertNotNil(try item("test", GlassButton.self))
                XCTAssertNotNil(try item("transfer", GlassButton.self))
                if ["s3", "r2"].contains(provider) {
                    XCTAssertEqual(try item("secret_access_key", NSSecureTextField.self).stringValue, "")
                    XCTAssertEqual(try item("bucket", NSTextField.self).stringValue, "fixture")
                } else {
                    XCTAssertNotNil(try item("connect", GlassButton.self))
                }
            }
        }
        backend.native.config["provider"] = "local"
        backend.native.publish()
        pane.resetConnection()
        pane.render()
        XCTAssertTrue(pane.credentialValues.isEmpty)
        XCTAssertTrue(pane.credentialFields.isEmpty)
        XCTAssertEqual(pane.section, .overview)
        XCTAssertNotNil(try item("redirect", GlassSwitch.self))
    }

    func testMixedLibraryGameActionsAndConfirmationMenu() async throws {
        try await choose(.saves)
        backend.games = [
            ["name": "Local", "appId": 1, "isLocal": true],
            ["name": "Both", "appId": 2, "isLocal": true, "isRemote": true],
            ["name": "Remote", "appId": 3, "isRemote": true]
        ]
        pane.render()
        for width in [480.0, 836.0] {
            resize(width, 428)
            try checkLayout()
            for id in 1...3 {
                let row = try item("game.\(id)", SettingRow.self)
                let names = tree(row).compactMap { $0.identifier?.rawValue }
                XCTAssertEqual(names.contains("cloud.backup.\(id)"), id != 3)
                XCTAssertEqual(names.contains("cloud.files.\(id)"), id != 1)
                XCTAssertTrue(names.contains("cloud.more.\(id)"))
                let menu = pane.gameMenu(id: id, local: id != 3)
                let titles = menu.items.filter { !$0.isSeparatorItem }.map(\.title)
                XCTAssertEqual(titles, id == 3 ? ["Delete Saves…"] : ["Show in Finder", "Delete Saves…"])
                XCTAssertTrue(menu.items.filter { !$0.isSeparatorItem }.allSatisfy { $0.tag == id })
            }
        }
    }

    func testManifestPinsAreDirectlyInlineAndPreserveUnsavedIDs() async throws {
        try await choose(.settings)
        try item("ids", NSTextField.self).stringValue = "620, 240"
        try item("pinning", GlassSwitch.self).state = .on
        try await click("pinning")
        XCTAssertFalse(tree(pane.view).contains { $0.identifier?.rawValue == "cloud.viewPins" })
        backend.manifestGames = (1...11).map { ["name": "Game \($0)", "appId": $0, "pins": 2] }
        pane.render()
        try await click("next")
        XCTAssertEqual(pane.listOffset, 8)
        XCTAssertNotNil(try item("pin.11", GlassSwitch.self))
        XCTAssertNotNil(try item("pinning", GlassSwitch.self))
        XCTAssertEqual(pane.section, .settings)
        XCTAssertEqual(try item("ids", NSTextField.self).stringValue, "620, 240")
        XCTAssertEqual(backend.selectedAppIDs, "620")
    }

    func testFileSheetDoesNotReuseAnotherGameOrParentSelection() async throws {
        try await choose(.saves)
        pane.listOffset = 8
        pane.searchText = "chapter"
        backend.cloudFiles = (1...10).map { ["name": "chapter-\($0).bin", "size": $0 * 123] }
        backend.cloudAppID = 620
        let sheet = CloudToolSheet(tool: .files(620, "Example"), backend: backend, autoLoad: false)
        sheet.view.layoutSubtreeIfNeeded()
        func control(_ name: String) throws -> NSButton {
            try XCTUnwrap(tree(sheet.view).first { $0.identifier?.rawValue == "cloud." + name } as? NSButton)
        }
        XCTAssertFalse(try control("deleteFiles").isEnabled)
        let toggle = try control("file.0")
        XCTAssertEqual((toggle as? GlassButton)?.glassKind, 4)
        toggle.state = .on
        XCTAssertTrue(toggle.sendAction(toggle.action, to: toggle.target))
        XCTAssertTrue(try control("deleteFiles").isEnabled)
        let next = try control("next")
        XCTAssertTrue(next.sendAction(next.action, to: next.target))
        XCTAssertEqual(sheet.content.currentSelection.count, 1)
        XCTAssertEqual(sheet.content.listOffset, 8)
        backend.cloudAppID = 730
        sheet.content.render()
        XCTAssertTrue(sheet.content.currentSelection.isEmpty)
        XCTAssertFalse(try control("deleteFiles").isEnabled)
        XCTAssertFalse(tree(sheet.view).contains { $0.identifier?.rawValue == "cloud.file.0" })
        XCTAssertTrue(pane.currentSelection.isEmpty)
        XCTAssertEqual(pane.listOffset, 8)
        XCTAssertEqual(pane.searchText, "chapter")
        XCTAssertEqual(pane.section, .saves)
    }

    func testOpenPickerClosesOnSectionChange() async throws {
        let picker = try item("location", GlassPicker.self)
        picker.performClick(nil)
        XCTAssertTrue(pane.view.subviews.contains { ($0 as? GlassSurface)?.menuOpen == true })
        try await choose(.settings)
        XCTAssertFalse(pane.view.subviews.contains { $0 is GlassSurface })
        XCTAssertEqual(backend.currentProvider, "local")
        try await choose(.overview)
        XCTAssertEqual(try item("location", GlassPicker.self).indexOfSelectedItem, 0)
    }

    func testCompactSheetBoundsAndLongNames() throws {
        for kind in [CloudTool.transfer, .files(620, String(repeating: "A long title ", count: 60)), .files(760, "")] {
            let sheet = CloudToolSheet(tool: kind, backend: backend, autoLoad: false)
            sheet.view.frame.size = NSSize(width: 460, height: 352)
            sheet.view.layoutSubtreeIfNeeded()
            let done = try XCTUnwrap(tree(sheet.view).first { $0.identifier?.rawValue == "cloud.done" } as? NSButton)
            let bounds = done.convert(done.bounds, to: sheet.view)
            XCTAssertEqual(bounds.maxX, sheet.view.bounds.maxX - 24, accuracy: 1)
            XCTAssertGreaterThanOrEqual(bounds.minY, sheet.content.view.frame.maxY)
            XCTAssertGreaterThan(sheet.content.scroll.contentView.bounds.height, 160)
            for field in tree(sheet.view).compactMap({ $0 as? NSTextField }) where !field.isDescendant(of: sheet.content.view) {
                XCTAssertLessThan(field.convert(field.bounds, to: sheet.view).maxX, bounds.minX)
            }
        }
    }

    // Opt-in capture of only the behind-desktop fixture window owned by this test process.
    // The test never selects another app or asks for screen recording access.
    @available(macOS 26.0, *)
    func testPreviewCloudWorkspace() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["MACSTEAM_PREVIEW_OUTPUT"] else { throw XCTSkip("Preview output not requested") }
        let version = environment["MACSTEAM_PREVIEW_VERSION"] ?? UpdaterManager.shared.currentVersion
        let previous = NSApp.appearance
        defer { NSApp.appearance = previous }
        let target = URL(fileURLWithPath: path)
        if let icon = environment["MACSTEAM_PREVIEW_ICON"] { NSApp.applicationIconImage = NSImage(contentsOfFile: icon) }
        let app = data.appendingPathComponent("storage/1/620/blobs")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try Data("fixture".utf8).write(to: app.appendingPathComponent("chapter01.bin"))
        backend.native.config["provider"] = "gdrive"
        backend.native.publish()
        pane.render()
        let bounds = NSRect(x: 0, y: 0, width: 1040, height: 666)
        let panel = NSPanel(contentRect: bounds, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isFloatingPanel = false
        panel.isReleasedWhenClosed = false
        panel.ignoresMouseEvents = true
        panel.hasShadow = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.collectionBehavior = [.transient, .ignoresCycle]
        panel.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        panel.setFrameOrigin(NSPoint(x: 12, y: 12))
        defer { panel.orderOut(nil); panel.close() }
        let root = try XCTUnwrap(panel.contentView)
        root.wantsLayer = true
        root.layer?.cornerRadius = 36
        root.layer?.masksToBounds = true
        host.contentViewController = nil
        pane.view.frame = NSRect(x: 204, y: 0, width: 836, height: 614)
        root.addSubview(pane.view)
        panel.order(.below, relativeTo: 0)
        XCTAssertFalse(panel.isKeyWindow)
        try await Task.sleep(for: .milliseconds(150))
        let process = try await SCShareableContent.currentProcess
        let window = try XCTUnwrap(process.windows.first { $0.windowID == CGWindowID(panel.windowNumber) })
        let filter = SCContentFilter(desktopIndependentWindow: window)
        func snapshot(_ name: String, _ appearance: NSAppearance.Name, narrow: Bool = false) async throws {
            let size = narrow ? NSSize(width: 720, height: 480) : bounds.size
            panel.setContentSize(size)
            NSApp.appearance = NSAppearance(named: appearance)
            panel.appearance = NSAppearance(named: appearance)
            root.subviews.compactMap { $0 as? GlassChromeView }.forEach { $0.removeFromSuperview() }
            let chrome = GlassChromeView(frame: root.bounds, version: version)
            chrome.select(.cloud)
            chrome.cloudTab = pane.section.rawValue
            root.addSubview(chrome)
            root.effectiveAppearance.performAsCurrentDrawingAppearance {
                root.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
            }
            pane.view.frame = NSRect(x: 204, y: 0, width: size.width - 204, height: size.height - 52)
            chrome.frame = root.bounds
            root.layoutSubtreeIfNeeded()
            chrome.invalidateBackdrop()
            panel.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(460))
            let config = SCScreenshotConfiguration()
            config.width = Int(size.width)
            config.height = Int(size.height)
            config.showsCursor = false
            config.ignoreShadows = true
            config.dynamicRange = .sdr
            let result = try await SCScreenshotManager.captureScreenshot(contentFilter: filter, configuration: config)
            let image = try XCTUnwrap(result.sdrImage)
            let bitmap = NSBitmapImageRep(cgImage: image)
            let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            try data.write(to: target.appendingPathComponent(name + ".png"))
        }
        // State 1: Installed and up to date (NO install banner!)
        backend.deploy = ["slssteamInstalled": true, "alreadyDeployed": true, "needsRepair": false, "updateAvailable": false, "statusMessage": "CloudRedirect is active."]
        pane.render()
        try await snapshot("overview-ready", .darkAqua)
        try await snapshot("overview-ready-light", .aqua)

        // State 2: Install needed (prominent Install action banner shown)
        backend.deploy = ["slssteamInstalled": true, "alreadyDeployed": false, "needsRepair": false, "updateAvailable": false]
        pane.render()
        try await snapshot("overview-install-needed", .darkAqua)

        // State 3: Saves tab (Games + Local Backups unified)
        backend.deploy = ["slssteamInstalled": true, "alreadyDeployed": true, "needsRepair": false, "updateAvailable": false, "statusMessage": "CloudRedirect is active."]
        backend.native.config["provider"] = "local"
        backend.native.publish()
        try await choose(.saves)
        backend.games = [
            ["name": "Portal 2", "appId": 620, "isLocal": true, "isRemote": true, "fileCount": 4, "sizeFormatted": "12 MB"],
            ["name": "Hades II", "appId": 1145350, "isLocal": true, "fileCount": 2, "sizeFormatted": "382 KB"],
            ["name": "Hollow Knight", "appId": 367520, "isRemote": true]
        ]
        backend.backups = [
            ["appId": 620, "path": "/tmp/b1", "timestamp": "2027-01-01T14:20:00Z", "fileCount": 4, "sizeFormatted": "12 MB"]
        ]
        backend.backupNames = [620: "Portal 2"]
        pane.render()
        try await snapshot("saves", .darkAqua)
        try await snapshot("saves-light", .aqua)

        // State 4: Settings tab (Sync + Manifest Pins + Steam removal)
        try await choose(.settings)
        try await snapshot("settings", .darkAqua)
        try await snapshot("settings-compact", .darkAqua, narrow: true)

        try await choose(.overview)
        let chrome = try XCTUnwrap(root.subviews.compactMap { $0 as? GlassChromeView }.first)
        var selected: [MainViewController.Item] = []
        chrome.onSelect = { selected.append($0) }
        func sidebarEvent(_ type: NSEvent.EventType, _ point: NSPoint) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(with: type, location: chrome.convert(point, to: nil),
                modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: panel.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
        }
        func center(_ index: Int) -> NSPoint {
            let r = chrome.sidebarRow(index)
            return NSPoint(x: r.midX, y: r.midY)
        }
        let elements = (chrome.accessibilityChildren() ?? []).compactMap { $0 as? NSAccessibilityElement }
        XCTAssertEqual(elements.compactMap { $0.accessibilityLabel() }, [
            "Apps", "Cloud Saves", "Steam", "Settings", "Overview", "Saves", "Settings"
        ])
        XCTAssertTrue(elements.allSatisfy { $0.isAccessibilityEnabled() })
        let steam = center(5), cloud = center(2)
        XCTAssertGreaterThan(steam.y, cloud.y)
        XCTAssertLessThan(chrome.sidebarRow(6).maxY, panel.frame.height - 76)
        chrome.mouseDown(with: try sidebarEvent(.leftMouseDown, steam))
        chrome.mouseDragged(with: try sidebarEvent(.leftMouseDragged, cloud))
        chrome.cancelOperation(nil)
        chrome.mouseUp(with: try sidebarEvent(.leftMouseUp, steam))
        XCTAssertTrue(selected.isEmpty)
        for point in [steam, cloud, center(6)] {
            chrome.mouseDown(with: try sidebarEvent(.leftMouseDown, point))
            chrome.mouseUp(with: try sidebarEvent(.leftMouseUp, point))
        }
        XCTAssertEqual(selected, [.steam, .cloud, .config(.settings)])
        XCTAssertEqual(chrome.visiblePage, 6)
        chrome.toggleSidebar()
        XCTAssertFalse((chrome.accessibilityChildren() ?? []).contains { $0 is NSAccessibilityElement })
        chrome.toggleSidebar()
        XCTAssertEqual(chrome.visiblePage, 6)

        root.subviews.forEach { $0.removeFromSuperview() }
        root.layer?.cornerRadius = 24
        backend.cloudAppID = 620
        backend.cloudFiles = (1...5).map { ["name": "chapter-0\($0).bin", "size": $0 * 2201] }
        for tool in [CloudTool.transfer, .files(620, "Portal 2")] {
            let sheet = CloudToolSheet(tool: tool, backend: backend, autoLoad: false)
            let size = NSSize(width: 580, height: tool == .transfer ? 330 : 494)
            panel.setContentSize(size)
            sheet.view.frame = root.bounds
            root.addSubview(sheet.view)
            if tool != .transfer {
                let selector = try XCTUnwrap(tree(sheet.view).first { $0.identifier?.rawValue == "cloud.file.1" } as? GlassButton)
                selector.state = .on
                XCTAssertTrue(selector.sendAction(selector.action, to: selector.target))
            }
            root.layoutSubtreeIfNeeded()
            panel.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(290))
            let config = SCScreenshotConfiguration()
            config.width = Int(size.width)
            config.height = Int(size.height)
            config.showsCursor = false
            config.ignoreShadows = true
            config.dynamicRange = .sdr
            let result = try await SCScreenshotManager.captureScreenshot(contentFilter: filter, configuration: config)
            let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(result.sdrImage))
            let data = try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
            try data.write(to: target.appendingPathComponent(tool == .transfer ? "transfer.png" : "files.png"))
            sheet.view.removeFromSuperview()
        }
    }
}
