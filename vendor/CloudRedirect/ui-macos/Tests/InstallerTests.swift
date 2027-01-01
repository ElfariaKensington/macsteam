import XCTest
@testable import CloudRedirectSupport
final class InstallerTests: XCTestCase {
    func testOnlyTheRegisteredRuntimeCountsAsLinked() {
        var plist: [String: Any] = ["LSEnvironment": ["DYLD_INSERT_LIBRARIES": "/other/cloud_redirect.dylib"]]
        XCTAssertFalse(RuntimeContent.registered(in: plist))
        RuntimeInstaller.updateInjection(&plist, installing: true)
        XCTAssertTrue(RuntimeContent.registered(in: plist))
        RuntimeInstaller.updateInjection(&plist, installing: false)
        XCTAssertFalse(RuntimeContent.registered(in: plist))
    }

    func testRuntimeStatusCannotOutliveItsSteamSession() {
        let status: [String: Any] = ["active": true, "pid": 42, "message": "Confirmed active"]
        let now = Date()
        func report(_ pid: Int32?, _ age: Double) -> String {
            RuntimeContent.sessionMessage(status, modified: now.addingTimeInterval(age), pid: pid, launched: now)
        }
        XCTAssertEqual(report(42, 1), "Confirmed active")
        XCTAssertNotEqual(report(42, -5), "Confirmed active")
        XCTAssertNotEqual(report(43, 1), "Confirmed active")
        XCTAssertEqual(report(nil, 1), "Steam is closed.")
    }

    func testInstallAndRemovalPreserveOtherInjectorsAndEnvironment() {
        let existing = "/Applications/Steam.app/Contents/MacOS/macsteam.dylib:/Applications/Steam.app/Contents/MacOS/notproton.dylib"
        var plist: [String: Any] = ["CFBundleIdentifier": "com.valvesoftware.steam", "LSEnvironment": ["DYLD_INSERT_LIBRARIES": existing, "CUSTOM_SETTING": "preserved"]]
        RuntimeInstaller.updateInjection(&plist, installing: true)
        RuntimeInstaller.updateInjection(&plist, installing: true)
        var environment = plist["LSEnvironment"] as! [String: String]
        XCTAssertEqual(environment["DYLD_INSERT_LIBRARIES"], existing + ":" + RuntimeInstaller.runtime.path)
        XCTAssertEqual(environment["CUSTOM_SETTING"], "preserved")
        RuntimeInstaller.updateInjection(&plist, installing: false)
        environment = plist["LSEnvironment"] as! [String: String]
        XCTAssertEqual(environment["DYLD_INSERT_LIBRARIES"], existing)
        XCTAssertEqual(environment["CUSTOM_SETTING"], "preserved")
        XCTAssertEqual(plist["CFBundleIdentifier"] as? String, "com.valvesoftware.steam")
    }
    func testRemovalOfOnlyInjectorClearsEmptyEnvironment() {
        var plist: [String: Any] = [:]
        RuntimeInstaller.updateInjection(&plist, installing: true)
        RuntimeInstaller.updateInjection(&plist, installing: false)
        XCTAssertNil(plist["LSEnvironment"])
    }
    func testChangedCredentialHelperIsReplacedOnUpdate() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let bundled = root.appendingPathComponent("bundled")
        let installed = root.appendingPathComponent("installed")
        try Data("trusted-build".utf8).write(to: installed)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: installed.path)
        try Data("new-build".utf8).write(to: bundled)
        try RuntimeInstaller.stageCredentialHelper(from: bundled, to: installed)
        XCTAssertEqual(try Data(contentsOf: installed), Data("new-build".utf8))
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: installed.path))
    }
    func testFirstInstallStagesExecutableCredentialHelper() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let bundled = root.appendingPathComponent("bundled")
        let installed = root.appendingPathComponent("installed")
        try Data("new-build".utf8).write(to: bundled)
        try RuntimeInstaller.stageCredentialHelper(from: bundled, to: installed)
        XCTAssertEqual(try Data(contentsOf: installed), Data("new-build".utf8))
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: installed.path))
    }
    func testOAuthFormEncodingDoesNotSplitSecretParameters() {
        XCTAssertEqual(OAuth.form(["key": "a&b+c=# space"]), "key=a%26b%2Bc%3D%23%20space")
    }
    func testRuntimeComparisonIgnoresSigningButDetectsChangedHelperContent() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let bundled = root.appendingPathComponent("bundled"), installed = root.appendingPathComponent("installed")
        for directory in [bundled, installed] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let runtime = directory.appendingPathComponent("cloud_redirect.dylib")
            try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: runtime)
            _ = try RuntimeInstaller.run(URL(fileURLWithPath: "/usr/bin/codesign"), ["--force", "--sign", "-", "--identifier", directory.lastPathComponent, runtime.path])
            let helper = directory.appendingPathComponent("cloud_redirect_credentials")
            try Data("same-build-A".utf8).write(to: helper)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)
        }
        XCTAssertTrue(try RuntimeContent.current(resources: bundled, installed: installed))
        let installedRuntime = installed.appendingPathComponent("cloud_redirect.dylib")
        let signedContents = try Data(contentsOf: installedRuntime)
        try RuntimeInstaller.stageCredentialHelper(from: bundled.appendingPathComponent("cloud_redirect.dylib"), to: installedRuntime)
        XCTAssertEqual(try Data(contentsOf: installedRuntime), signedContents)
        let helper = installed.appendingPathComponent("cloud_redirect_credentials")
        try Data("same-build-B".utf8).write(to: helper)
        XCTAssertFalse(try RuntimeContent.current(resources: bundled, installed: installed))
        try FileManager.default.removeItem(at: helper)
        XCTAssertFalse(try RuntimeContent.current(resources: bundled, installed: installed))
    }

    func testManifestAndReceiptSuppressPhantomRebuildsButDetectRealChangesAndTampering() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let bundled = root.appendingPathComponent("bundled")
        let installed = root.appendingPathComponent("installed")
        let receiptURL = root.appendingPathComponent("runtime-install.json")
        for dir in [bundled, installed] {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for (name, bytes) in [("cloud_redirect.dylib", "dylib-v1"), ("cloud_redirect_credentials", "helper-v1")] {
                let file = dir.appendingPathComponent(name)
                try Data(bytes.utf8).write(to: file)
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
            }
        }
        func writeManifest(_ hash: String) throws {
            let manifest = RuntimeManifest(version: "2.6.6", sourceHash: hash)
            let data = try JSONEncoder().encode(manifest)
            try data.write(to: bundled.appendingPathComponent(RuntimeContent.manifestFileName))
        }
        try writeManifest("source-hash-1")
        try RuntimeContent.recordInstall(resources: bundled, installed: installed, receiptURL: receiptURL)

        // 1. Rebuild on a different toolchain changes binary bytes, but sourceHash is unchanged -> no update.
        try Data("dylib-v1-recompiled".utf8).write(to: bundled.appendingPathComponent("cloud_redirect.dylib"))
        XCTAssertTrue(try RuntimeContent.current(resources: bundled, installed: installed, receiptURL: receiptURL))

        // 2. Actual source change bumps sourceHash -> update required.
        try writeManifest("source-hash-2")
        XCTAssertFalse(try RuntimeContent.current(resources: bundled, installed: installed, receiptURL: receiptURL))

        // 3. Even with matching sourceHash, external tampering with installed binary triggers update.
        try writeManifest("source-hash-1")
        XCTAssertTrue(try RuntimeContent.current(resources: bundled, installed: installed, receiptURL: receiptURL))
        try Data("tampered-dylib".utf8).write(to: installed.appendingPathComponent("cloud_redirect.dylib"))
        XCTAssertFalse(try RuntimeContent.current(resources: bundled, installed: installed, receiptURL: receiptURL))
    }

    func testMachOFingerprintIgnoresLCUUIDChurn() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let a = root.appendingPathComponent("a")
        let b = root.appendingPathComponent("b")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: a)
        var data = try Data(contentsOf: a)
        RuntimeContent.zeroMachOUUID(&data)
        try data.write(to: b)
        let strippedB = try RuntimeContent.fingerprint(b)
        // Re-sign copy a and confirm its normalized fingerprint matches zeroed-UUID copy b.
        _ = try RuntimeInstaller.run(URL(fileURLWithPath: "/usr/bin/codesign"), ["--force", "--sign", "-", a.path])
        let strippedA = try RuntimeContent.fingerprint(a)
        XCTAssertEqual(strippedA, strippedB)
    }
}
