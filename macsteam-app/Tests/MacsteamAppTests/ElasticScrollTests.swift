import AppKit
import XCTest
@testable import MacsteamApp

@MainActor
final class ElasticScrollTests: XCTestCase {
    func testWheelTravelMatchesAcrossRefreshRates() {
        func position(_ frames: [TimeInterval]) -> CGFloat {
            var wheel = WheelMotion(position: 0, now: 0)
            wheel.push(32, viewport: 400, limits: 0...800, now: 0)
            wheel.push(32, viewport: 400, limits: 0...800, now: 0)
            var previous: CGFloat = 0
            for time in frames {
                _ = wheel.advance(now: time, viewport: 400, limits: 0...800)
                XCTAssertGreaterThanOrEqual(wheel.position, previous)
                XCTAssertLessThanOrEqual(wheel.position, 64)
                previous = wheel.position
            }
            return wheel.position
        }
        let sixty = position((1...6).map { Double($0) / 60 })
        XCTAssertGreaterThan(sixty, 32)
        XCTAssertLessThan(sixty, 64)
        XCTAssertEqual(sixty, position((1...12).map { Double($0) / 120 }), accuracy: 0.001)
        XCTAssertEqual(sixty, position([0.008, 0.024, 0.073, 0.1]), accuracy: 0.001)
        XCTAssertEqual(position([0.1, 0.5]), 64)
    }

    func testRapidInputIsBoundedAndReversalIsImmediate() {
        var wheel = WheelMotion(position: 400, now: 0)
        for _ in 0..<100 { wheel.push(32, viewport: 300, limits: 0...3000, now: 0) }
        var forward = wheel
        XCTAssertFalse(forward.advance(now: 1, viewport: 300, limits: 0...3000))
        XCTAssertEqual(forward.position, 700)
        XCTAssertTrue(wheel.advance(now: 0.06, viewport: 300, limits: 0...3000))
        let before = wheel.position
        wheel.push(-32, viewport: 300, limits: 0...3000, now: 0.06)
        XCTAssertTrue(wheel.advance(now: 0.07, viewport: 300, limits: 0...3000))
        XCTAssertLessThan(wheel.position, before)
        XCTAssertFalse(wheel.advance(now: 1, viewport: 300, limits: 0...3000))
        XCTAssertEqual(wheel.position, before - 32)
    }

    func testBothEdgesResistAndReturnToTheExactInset() {
        for direction: CGFloat in [-1, 1] {
            let edge: CGFloat = direction < 0 ? -24 : 850
            var wheel = WheelMotion(position: edge, now: 0)
            for frame in 1...24 {
                let time = Double(frame) / 120
                wheel.push(80 * direction, viewport: 400, limits: -24...850, now: time)
                XCTAssertTrue(wheel.advance(now: time, viewport: 400, limits: -24...850))
                XCTAssertLessThan(abs(wheel.position - edge), 48)
            }
            XCTAssertGreaterThan((wheel.position - edge) * direction, 10)
            XCTAssertTrue(wheel.advance(now: 0.36, viewport: 400, limits: -24...850))
            XCTAssertFalse(wheel.advance(now: 0.8, viewport: 400, limits: -24...850))
            XCTAssertEqual(wheel.position, edge)
        }
    }

    func testFlickReachesEdgeAndOneReverseTickReturnsInside() {
        var wheel = WheelMotion(position: 500, now: 0)
        wheel.push(400, viewport: 400, limits: 0...800, now: 0)
        for frame in 1...11 {
            _ = wheel.advance(now: Double(frame) / 60, viewport: 400, limits: 0...800)
        }
        XCTAssertGreaterThan(wheel.position, 800)
        wheel.push(-32, viewport: 400, limits: 0...800, now: 0.19)
        XCTAssertFalse(wheel.advance(now: 0.8, viewport: 400, limits: 0...800))
        XCTAssertEqual(wheel.position, 768)
    }

    func testAppendedPageExtendsTravelBeforeBounce() {
        var wheel = WheelMotion(position: 790, now: 0)
        wheel.push(100, viewport: 400, limits: 0...800, now: 0)
        XCTAssertTrue(wheel.advance(now: 0.03, viewport: 400, limits: 0...800))
        XCTAssertFalse(wheel.advance(now: 0.6, viewport: 400, limits: 0...1600))
        XCTAssertEqual(wheel.position, 890)
    }

    private func event(_ lines: Int32, unit: CGScrollEventUnit = .line,
                       horizontal: Int32 = 0, flags: CGEventFlags = []) throws -> NSEvent {
        let cg = try XCTUnwrap(CGEvent(scrollWheelEvent2Source: nil, units: unit, wheelCount: 2,
                                      wheel1: lines, wheel2: horizontal, wheel3: 0))
        cg.flags = flags
        return try XCTUnwrap(NSEvent(cgEvent: cg))
    }

    func testPrecisionHorizontalModifiedAndReducedMotionUseAppKit() throws {
        _ = NSApplication.shared
        let wheel = try event(-1)
        XCTAssertTrue(ElasticScrollView.handlesWheel(wheel, reduceMotion: false))
        XCTAssertFalse(ElasticScrollView.handlesWheel(wheel, reduceMotion: true))
        for input in try [event(-1, unit: .pixel), event(0, horizontal: 1),
                          event(-1, flags: .maskShift), event(-1, flags: .maskControl)] {
            XCTAssertFalse(ElasticScrollView.handlesWheel(input, reduceMotion: false))
        }
    }

    func testStoreWheelReachesPagingAndSearchInterruptsMotion() async throws {
        _ = NSApplication.shared
        try XCTSkipIf(NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
        let frame = NSRect(x: 0, y: 0, width: 680, height: 540)
        let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
        let grid = StorePosterGrid(count: { 80 }) { index in
            .init(id: nil, name: "Game \(index)", detail: "", actionTitle: "Add",
                  enabled: true, complete: false, action: {})
        }
        grid.beginSearch("Game")
        window.contentView = grid
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) - 1)
        window.order(.below, relativeTo: 0)
        defer { window.orderOut(nil) }
        grid.reloadData()
        grid.layoutSubtreeIfNeeded()
        let document = try XCTUnwrap(grid.documentView)
        document.layoutSubtreeIfNeeded()
        let end = document.frame.height - grid.contentSize.height
        XCTAssertGreaterThan(end, 3000)
        grid.scrollImmediately(to: NSPoint(x: 0, y: end - 180))
        let start = grid.contentView.bounds.minY
        var samples: [CGFloat] = []
        grid.onNearEnd = { [weak grid] in
            if let grid { samples.append(grid.contentView.bounds.minY) }
        }
        document.scrollWheel(with: try event(-2))
        XCTAssertEqual(grid.contentView.bounds.minY, start)
        try await Task.sleep(for: .milliseconds(550))
        XCTAssertTrue(samples.contains { $0 > start && $0 < start + 64 })
        XCTAssertEqual(grid.contentView.bounds.minY, start + 64, accuracy: 0.5)
        grid.scrollImmediately(to: NSPoint(x: 0, y: end))
        samples.removeAll()
        grid.scrollWheel(with: try event(-3))
        try await Task.sleep(for: .milliseconds(550))
        XCTAssertTrue(samples.contains { $0 > end })
        XCTAssertEqual(grid.contentView.bounds.minY, end, accuracy: 0.5)
        grid.scrollWheel(with: try event(4))
        grid.beginSearch("New")
        XCTAssertEqual(grid.contentView.bounds.minY, 0)
        grid.scrollWheel(with: try event(-3))
        grid.beginSearch("Next")
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(grid.contentView.bounds.minY, 0)
    }
}
