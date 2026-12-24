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
}
