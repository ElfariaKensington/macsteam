import AppKit
import XCTest
@testable import MacsteamApp

@MainActor
final class LibrarySelectionTests: XCTestCase {
    private struct Fixture {
        let store: ConfigStore
        let list: AppCardListView
        let gallery: LibraryGallery
        let grid: PosterCollectionView
        let window: NSWindow
    }

    private func fixture(_ ids: [Int] = [101, 102, 103, 104, 105],
                         parents: [Int: Int] = [:]) throws -> Fixture {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let store = ConfigStore(configFile: root.appendingPathComponent("config.yaml"),
                                backupDir: root.appendingPathComponent("backups"), autoSyncSteam: false)
        try store.mutate {
            $0.apps = ids
            $0.appParents = parents
            for id in ids { $0.appNames[id] = "Game \(id)" }
        }
        let list = AppCardListView(store: store)
        let gallery = LibraryGallery(list: list)
        list.onChange = { [weak gallery] in gallery?.reload() }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 740),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = gallery
        let scroll = try XCTUnwrap(gallery.subviews.compactMap { $0 as? NSScrollView }.first)
        let grid = try XCTUnwrap(scroll.documentView as? PosterCollectionView)
        gallery.layoutSubtreeIfNeeded()
        grid.layoutSubtreeIfNeeded()
        return Fixture(store: store, list: list, gallery: gallery, grid: grid, window: window)
    }

    private func button(_ title: String, in parent: NSView) throws -> NSButton {
        func find(_ view: NSView) -> NSButton? {
            if let button = view as? NSButton, button.title == title { return button }
            for child in view.subviews {
                if let button = find(child) { return button }
            }
            return nil
        }
        return try XCTUnwrap(find(parent), title)
    }

    private func key(_ code: UInt16, in fixture: Fixture) throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: fixture.window.windowNumber, context: nil,
            characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: code))
        fixture.grid.keyDown(with: event)
    }

    func testModifierClicksReachThePosterWithoutOpeningItsMenu() throws {
        let f = try fixture()
        // AppKit dispatches mouse events only to ordered windows. Keep this one behind the desktop.
        f.window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        f.window.order(.below, relativeTo: 0)
        defer { f.window.orderOut(nil) }
        func click(_ index: Int, _ flags: NSEvent.ModifierFlags) throws {
            let item = try XCTUnwrap(f.grid.item(at: IndexPath(item: index, section: 0)))
            let point = item.view.convert(NSPoint(x: 40, y: 40), to: nil)
            XCTAssertTrue(f.gallery.hitTest(point) is NSButton)
            func mouse(_ type: NSEvent.EventType) throws -> NSEvent {
                try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: flags,
                    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: f.window.windowNumber,
                    context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
            }
            NSApp.postEvent(try mouse(.leftMouseUp), atStart: true)
            f.window.sendEvent(try mouse(.leftMouseDown))
            XCTAssertTrue(f.window.childWindows?.isEmpty ?? true)
        }
        try click(0, .command)
        XCTAssertEqual(f.gallery.selectedGameIDs, [105])
        try click(2, .shift)
        XCTAssertEqual(f.gallery.selectedGameIDs, [105, 104, 103])
        try click(1, [])
        XCTAssertEqual(f.gallery.selectedGameIDs, [105, 103])
    }

    func testWheelBounceAndProgrammaticScrollPreserveSelection() async throws {
        try XCTSkipIf(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        let f = try fixture(Array(101...160))
        f.window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        f.window.order(.below, relativeTo: 0)
        defer { f.window.orderOut(nil) }
        let scroll = try XCTUnwrap(f.grid.enclosingScrollView as? ElasticScrollView)
        f.gallery.selectAll(nil)
        f.gallery.layoutSubtreeIfNeeded()
        let selected = f.gallery.selectedGameIDs
        XCTAssertFalse(selected.isEmpty)
        let cg = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: .line, wheelCount: 1,
                                      wheel1: 3, wheel2: 0, wheel3: 0))
        cg.flags = []
        let up = try XCTUnwrap(NSEvent(cgEvent: cg))
        f.grid.scrollWheel(with: up)
        var lowest: CGFloat = 0
        for _ in 0..<50 {
            try await Task.sleep(for: .milliseconds(10))
            lowest = min(lowest, scroll.contentView.bounds.minY)
        }
        XCTAssertLessThan(lowest, 0)
        XCTAssertEqual(scroll.contentView.bounds.minY, 0)
        f.grid.scrollWheel(with: up)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: 160))
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(scroll.contentView.bounds.minY, 160)
        XCTAssertEqual(f.gallery.selectedGameIDs, selected)
    }

    func testNarrowWindowKeepsActionsVisibleAfterScrolling() throws {
        let f = try fixture(Array(101...160))
        f.window.setContentSize(NSSize(width: 720, height: 480))
        f.gallery.leadingInset = 240
        f.gallery.layoutSubtreeIfNeeded()
        let select = try button("Select", in: f.gallery)
        XCTAssertFalse(select.isHiddenOrHasHiddenAncestor)
        select.performClick(nil)
        f.gallery.selectAll(nil)
        f.gallery.layoutSubtreeIfNeeded()
        let controls = try ["Deselect All", "Cancel", "Remove…"].map { try button($0, in: f.gallery) }
        let frames = controls.map { $0.convert($0.bounds, to: f.gallery) }
        for frame in frames {
            XCTAssertGreaterThan(frame.minX, 240)
            XCTAssertLessThanOrEqual(frame.maxX, 720 - 24)
            XCTAssertGreaterThanOrEqual(frame.minY, 10)
            XCTAssertLessThan(frame.maxY, 60)
            XCTAssertGreaterThan(frame.width, 55)
        }
        XCTAssertLessThan(frames[0].maxX, frames[1].minX)
        XCTAssertLessThan(frames[1].maxX, frames[2].minX)
        let scroll = try XCTUnwrap(f.grid.enclosingScrollView)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: f.grid.bounds.height - scroll.contentSize.height))
        f.gallery.layoutSubtreeIfNeeded()
        XCTAssertEqual(controls.map { $0.convert($0.bounds, to: f.gallery) }, frames)
        XCTAssertEqual(f.gallery.selectedGameIDs.count, 60)
        XCTAssertTrue(f.grid.visibleItems().allSatisfy { $0.isSelected })
    }

    func testCommandToggleAndShiftRangeUseDisplayedOrder() throws {
        let f = try fixture()
        XCTAssertFalse(f.gallery.clickGame(104, modifiers: []))
        XCTAssertFalse(f.gallery.isSelecting)
        XCTAssertTrue(f.gallery.clickGame(102, modifiers: .shift))
        XCTAssertEqual(f.gallery.selectedGameIDs, [104, 103, 102])
        f.gallery.clickGame(105, modifiers: .command)
        f.gallery.clickGame(103, modifiers: [.command, .shift])
        XCTAssertEqual(f.gallery.selectedGameIDs, [105, 104, 103, 102])
        f.gallery.clickGame(104, modifiers: [])
        f.gallery.clickGame(102, modifiers: .command)
        XCTAssertEqual(f.gallery.selectedGameIDs, [105, 103])
        try key(53, in: f)
        XCTAssertFalse(f.gallery.isSelecting)
        XCTAssertTrue(f.gallery.selectedGameIDs.isEmpty)
        XCTAssertFalse(f.gallery.clickGame(101, modifiers: []))
    }

    func testSelectAllDeselectAndCancelFromControls() throws {
        let f = try fixture()
        try button("Select", in: f.gallery).performClick(nil)
        f.gallery.layoutSubtreeIfNeeded()
        XCTAssertTrue(f.gallery.isSelecting)
        XCTAssertTrue(f.window.firstResponder === f.grid)
        let remove = try button("Remove…", in: f.gallery)
        XCTAssertFalse(remove.isEnabled)
        let first = try XCTUnwrap(f.grid.item(at: IndexPath(item: 0, section: 0)))
        let action = try XCTUnwrap(first.view.subviews.compactMap { $0 as? NSButton }.first)
        action.performClick(nil)
        XCTAssertEqual(f.gallery.selectedGameIDs, [105])
        XCTAssertTrue(first.isSelected)
        XCTAssertTrue(remove.isEnabled)
        XCTAssertEqual(action.accessibilityRole(), .checkBox)
        try button("Select All", in: f.gallery).performClick(nil)
        XCTAssertEqual(f.gallery.selectedGameIDs.count, 5)
        try button("Deselect All", in: f.gallery).performClick(nil)
        XCTAssertTrue(f.gallery.selectedGameIDs.isEmpty)
        XCTAssertFalse(remove.isEnabled)
        try button("Cancel", in: f.gallery).performClick(nil)
        XCTAssertFalse(f.gallery.isSelecting)
        XCTAssertEqual(action.accessibilityRole(), .button)
        XCTAssertEqual(f.store.config.apps, [101, 102, 103, 104, 105])
    }

    func testFilteringRetainsOnlyVisibleIDsAndSelectAllRespectsQuery() throws {
        let f = try fixture([201, 301, 202, 302])
        f.gallery.clickGame(301, modifiers: .command)
        f.gallery.clickGame(201, modifiers: [])
        f.list.filter("30")
        f.gallery.reload(search: "30")
        XCTAssertEqual(f.gallery.selectedGameIDs, [301])
        f.grid.selectAll(nil)
        XCTAssertEqual(f.gallery.selectedGameIDs, [301, 302])
        f.list.filter("")
        f.gallery.reload(search: "")
        XCTAssertEqual(f.gallery.selectedGameIDs, [301, 302])
        f.gallery.reload()
        XCTAssertEqual(f.gallery.selectedGameIDs, [301, 302])
        f.list.filter("no match here")
        f.gallery.reload(search: "no match here")
        XCTAssertFalse(f.gallery.isSelecting)
        XCTAssertTrue(f.gallery.selectedGameIDs.isEmpty)
    }

    func testRemoveMultipleGamesWithDLCConfirmsOnceAndPersistsOnce() throws {
        let f = try fixture([101, 111, 112, 202, 222, 303, 333], parents: [111: 101, 112: 101, 222: 202, 333: 303])
        var confirmations: [[Int]] = []
        var mutations: [[Int]] = []
        f.list.confirmRemoval = { confirmations.append($0); return true }
        f.list.performRemoval = { [store = f.store] ids in
            mutations.append(ids)
            do { try store.removeApps(ids); return true } catch { XCTFail(error.localizedDescription); return false }
        }
        f.gallery.clickGame(202, modifiers: .command)
        f.gallery.clickGame(101, modifiers: .command)
        try key(51, in: f)
        XCTAssertEqual(confirmations, [[101, 111, 112, 202, 222]])
        XCTAssertEqual(mutations, confirmations)
        f.store.load()
        XCTAssertEqual(f.store.config.apps, [303, 333])
        XCTAssertEqual(f.store.config.appParents, [333: 303])
        XCTAssertEqual(f.gallery.currentID, 303)
        XCTAssertFalse(f.gallery.isSelecting)
        XCTAssertEqual(f.grid.numberOfItems(inSection: 0), 1)
    }

    func testDeclineAndFailedWriteKeepSelectionAndSuccessfulRetryClearsIt() throws {
        let f = try fixture()
        var attempts = 0
        f.list.confirmRemoval = { _ in false }
        f.list.performRemoval = { _ in attempts += 1; return false }
        f.grid.selectAll(nil)
        try key(117, in: f)
        XCTAssertEqual(attempts, 0)
        XCTAssertEqual(f.gallery.selectedGameIDs.count, 5)
        f.list.confirmRemoval = { _ in true }
        try button("Remove…", in: f.gallery).performClick(nil)
        XCTAssertEqual(attempts, 1)
        XCTAssertEqual(f.gallery.selectedGameIDs.count, 5)
        f.list.performRemoval = { [store = f.store] ids in
            do { try store.removeApps(ids); return true } catch { return false }
        }
        let command = #selector(DeletingOutlineView.removeApps(_:))
        XCTAssertTrue(f.grid.tryToPerform(command, with: nil))
        XCTAssertFalse(f.gallery.isSelecting)
        XCTAssertTrue(f.store.config.apps.isEmpty)
        XCTAssertNil(f.gallery.currentID)
    }

    func testRemovalSummaryCountsAllDescendantsAndLimitsNames() throws {
        let f = try fixture([100, 101, 102, 200, 201, 300, 400], parents: [101: 100, 102: 101, 201: 200])
        let ids = [100, 101, 200, 300, 400]
        var preview: [Int] = []
        f.list.confirmRemoval = { preview = $0; return false }
        XCTAssertFalse(f.list.remove(ids: ids))
        XCTAssertEqual(preview, f.store.config.apps)
        let prompt = f.list.removalPrompt(for: preview)
        XCTAssertEqual(prompt.title, "Remove 4 games and 3 DLC items?")
        XCTAssertTrue(prompt.detail.contains("1 more"))
        XCTAssertEqual(f.list.removalPrompt(for: [101, 201]).title, "Remove 2 DLC items?")
    }

    func testLeavingLibraryDiscardsSelection() throws {
        let f = try fixture()
        f.gallery.selectAll(nil)
        f.window.contentView = nil
        XCTAssertFalse(f.gallery.isSelecting)
        XCTAssertTrue(f.gallery.selectedGameIDs.isEmpty)
    }
}
