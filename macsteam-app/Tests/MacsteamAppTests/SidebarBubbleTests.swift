import AppKit
import XCTest
@testable import MacsteamApp

@MainActor
final class SidebarBubbleTests: XCTestCase {
    func testSidebarBubbleReleaseOutsideLandsOnLastHoveredItem() async throws {
        _ = NSApplication.shared
        let window = NSPanel(contentRect: NSRect(x: 100, y: 100, width: 900, height: 600),
                             styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        window.alphaValue = 0
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        window.contentView = root
        let chrome = GlassChromeView(frame: root.bounds, version: "0.8.3.15")
        root.addSubview(chrome)
        window.order(.below, relativeTo: 0)
        defer { window.orderOut(nil) }
        chrome.layoutSubtreeIfNeeded()
        chrome.invalidateBackdrop()
        window.displayIfNeeded()
        try await Task.sleep(for: .milliseconds(250))

        let appsRect = chrome.sidebarRow(1)
        let steamRect = chrome.sidebarRow(10)
        let settingsRect = chrome.sidebarRow(11)
        XCTAssertGreaterThan(appsRect.height, 0, "Expected Apps row layout")
        XCTAssertGreaterThan(steamRect.height, 0, "Expected Steam row layout")
        XCTAssertGreaterThan(settingsRect.height, 0, "Expected Settings row layout")

        var selected: [MainViewController.Item] = []
        chrome.onSelect = { selected.append($0) }

        func mouseEvent(_ type: NSEvent.EventType, _ point: NSPoint) throws -> NSEvent {
            try XCTUnwrap(NSEvent.mouseEvent(
                with: type,
                location: chrome.convert(point, to: nil),
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: window.windowNumber,
                context: nil,
                eventNumber: 1,
                clickCount: 1,
                pressure: 1
            ))
        }

        // 1. Drag from Apps down to Settings, drift horizontally outside sidebar, release -> lands on Settings.
        chrome.mouseDown(with: try mouseEvent(.leftMouseDown, NSPoint(x: appsRect.midX, y: appsRect.midY)))
        chrome.mouseDragged(with: try mouseEvent(.leftMouseDragged, NSPoint(x: settingsRect.midX, y: settingsRect.midY)))
        chrome.mouseDragged(with: try mouseEvent(.leftMouseDragged, NSPoint(x: 540, y: settingsRect.midY)))
        chrome.mouseUp(with: try mouseEvent(.leftMouseUp, NSPoint(x: 540, y: settingsRect.midY)))
        XCTAssertEqual(selected.last, .config(.settings))
        XCTAssertEqual(chrome.visiblePage, 11)

        // 2. Drag from Settings up toward Steam while outside horizontally, release outside -> lands on Steam.
        chrome.mouseDown(with: try mouseEvent(.leftMouseDown, NSPoint(x: settingsRect.midX, y: settingsRect.midY)))
        chrome.mouseDragged(with: try mouseEvent(.leftMouseDragged, NSPoint(x: 620, y: steamRect.midY)))
        chrome.mouseUp(with: try mouseEvent(.leftMouseUp, NSPoint(x: 620, y: steamRect.midY)))
        XCTAssertEqual(selected.last, .steam)
        XCTAssertEqual(chrome.visiblePage, 10)

        // 3. Drag past top edge while outside -> clamps to Apps and lands on Apps.
        chrome.mouseDown(with: try mouseEvent(.leftMouseDown, NSPoint(x: steamRect.midX, y: steamRect.midY)))
        chrome.mouseDragged(with: try mouseEvent(.leftMouseDragged, NSPoint(x: 500, y: 10)))
        chrome.mouseUp(with: try mouseEvent(.leftMouseUp, NSPoint(x: 500, y: 10)))
        XCTAssertEqual(selected.last, .config(.apps))
        XCTAssertEqual(chrome.visiblePage, 1)

        // 4. Cancel during drag still aborts selection cleanly.
        let countBeforeCancel = selected.count
        chrome.mouseDown(with: try mouseEvent(.leftMouseDown, NSPoint(x: appsRect.midX, y: appsRect.midY)))
        chrome.mouseDragged(with: try mouseEvent(.leftMouseDragged, NSPoint(x: 500, y: settingsRect.midY)))
        chrome.cancelOperation(nil)
        chrome.mouseUp(with: try mouseEvent(.leftMouseUp, NSPoint(x: 500, y: settingsRect.midY)))
        XCTAssertEqual(selected.count, countBeforeCancel)
        XCTAssertEqual(chrome.visiblePage, 1)
    }
}
