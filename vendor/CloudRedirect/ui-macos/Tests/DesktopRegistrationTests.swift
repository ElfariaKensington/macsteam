import XCTest
@testable import CloudRedirectSupport

final class DesktopRegistrationTests: XCTestCase {
    func testProviderUsesItsOwnRegistration() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        let records = [
            "gdrive": ["client": "first", "secret": "sample"],
            "onedrive": ["client": "second", "secret": "demo"]
        ]
        try PropertyListEncoder().encode(records).write(to: file)
        let google = try OAuth.registration(for: "gdrive", in: file)
        let oneDrive = try OAuth.registration(for: "onedrive", in: file)
        XCTAssertEqual(google.client, "first")
        XCTAssertEqual(google.secret, "sample")
        XCTAssertEqual(oneDrive.client, "second")
        XCTAssertEqual(oneDrive.secret, "demo")
        XCTAssertNotEqual(google.token, oneDrive.token)
        XCTAssertThrowsError(try OAuth.registration(for: "unknown", in: file))
    }

    func testMissingOrMalformedRegistrationStopsBeforeLogin() throws {
        XCTAssertThrowsError(try OAuth.registration(for: "gdrive", in: nil))
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("invalid".utf8).write(to: file)
        XCTAssertThrowsError(try OAuth.registration(for: "gdrive", in: file))
        try PropertyListEncoder().encode(["onedrive": ["client": "empty", "secret": ""]]).write(to: file)
        XCTAssertThrowsError(try OAuth.registration(for: "onedrive", in: file))
    }
}
