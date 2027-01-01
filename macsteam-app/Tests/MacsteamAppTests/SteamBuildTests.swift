import Foundation
import XCTest
@testable import MacsteamApp

final class SteamBuildTests: XCTestCase {
    private let fm = FileManager.default
    private var signatures: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("signatures")
    }

    private func scratch() throws -> URL {
        let url = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: url, withIntermediateDirectories: false)
        addTeardownBlock { try FileManager.default.removeItem(at: url) }
        return url
    }

    func testLatestBundledProfileAndManifestAgree() throws {
        let builds = try fm.contentsOfDirectory(at: signatures.appendingPathComponent("macos.arm64"),
                                               includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }.compactMap { UInt64($0.deletingPathExtension().lastPathComponent) }
        XCTAssertEqual(builds.max(), MacCrab.supportedVersion)
        try MacCrab.validateTarget(signatures: signatures)
        XCTAssertThrowsError(try MacCrab.validateTarget(signatures: nil))
        let root = try scratch()
        let arch = root.appendingPathComponent("macos.arm64")
        try Paths.ensureDir(arch)
        let profile = arch.appendingPathComponent("\(MacCrab.supportedVersion).json")
        try #"{"steam_build":"9","platform":"macos","arch":"arm64","signatures":[{}]}"#
            .write(to: profile, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try MacCrab.validateTarget(signatures: root))
    }

    func testDirectionTakesPriorityOverIntegrationStatus() {
        let target = MacCrab.supportedVersion
        let states: [SteamInstaller.Status] = [
            .notInstalled, .foreign, .installed, .outdated(bundled: "2", deployed: "1")
        ]
        for state in states {
            func title(_ version: UInt64?) -> String {
                SteamInstaller.installTitle(status: state, change: MacCrab.Change.required(for: version))
            }
            XCTAssertEqual(title(1794424036), "Update")
            XCTAssertEqual(title(target - 1), "Update")
            XCTAssertEqual(title(9), "Update")
            XCTAssertEqual(title(target + 1), "Downgrade")
            XCTAssertEqual(title(10_000_000_000), "Downgrade")
            XCTAssertEqual(title(nil), "Restore")
        }
        XCTAssertNil(MacCrab.Change.required(for: target))
        XCTAssertEqual(SteamInstaller.installTitle(status: .installed, change: nil), "Reinstall")
        XCTAssertEqual(SteamInstaller.installTitle(status: .notInstalled, change: nil), "Install")
    }

    func testSignedManifestTakesPriorityEvenWhenUnreadable() throws {
        let dir = try scratch()
        let names = MacCrab.manifestNames.map { dir.appendingPathComponent($0) }
        XCTAssertNil(MacCrab.detectedVersion(in: dir))
        for i in names.indices.reversed() {
            try "\t\"version\"\t\"\(i+1)\"\r\n".write(to: names[i], atomically: true, encoding: .utf8)
            XCTAssertEqual(MacCrab.detectedVersion(in: dir), UInt64(i+1))
        }
        for bad in ["0", "12junk", "-2", "+1", "0007", "18446744073709551616", ""] {
            try "\"version\" \"\(bad)\"".write(to: names[0], atomically: true, encoding: .utf8)
            XCTAssertNil(MacCrab.detectedVersion(in: dir))
        }
    }

    func testManifestAloneCannotProveAnUpdate() throws {
        let dir = try scratch()
        let pkg = dir.appendingPathComponent("package")
        try Paths.ensureDir(pkg)
        try PinnedManifest.text.write(to: pkg.appendingPathComponent(MacCrab.manifestNames[0]),
                                      atomically: true, encoding: .utf8)
        XCTAssertEqual(MacCrab.detectedVersion(in: pkg), MacCrab.supportedVersion)
        XCTAssertThrowsError(try MacCrab.verifyClient(in: dir))
        try "file\nsteamclient.dylib,1;2;3\nsteam_osx,1;2;3\n"
            .write(to: pkg.appendingPathComponent("steam_client_signed-2_osx.installed"),
                   atomically: true, encoding: .utf8)
        XCTAssertTrue(MacCrab.hasInstallRecord(in: pkg))
        try Data([1]).write(to: dir.appendingPathComponent("steamclient.dylib"))
        XCTAssertThrowsError(try MacCrab.verifyClient(in: dir))
    }

    func testImmutableClientFilesAreUnlockedBeforeUpdate() throws {
        let root = try scratch()
        defer { _ = Subprocess.run("/usr/bin/chflags", ["-R", "nouchg", root.path]) }
        let pkg = root.appendingPathComponent("package")
        try Paths.ensureDir(pkg)
        let dylib = root.appendingPathComponent("steamclient.dylib")
        let manifest = pkg.appendingPathComponent("steam_client_signed-2_osx.manifest")
        for file in [dylib, manifest] {
            try Data("old".utf8).write(to: file)
            let result = Subprocess.run("/usr/bin/chflags", ["uchg", file.path])
            XCTAssertEqual(result.code, 0, result.stderr)
        }
        try SteamInstaller.clearImmutableFlags(in: root)
        XCTAssertNoThrow(try fm.moveItem(at: dylib, to: root.appendingPathComponent("steamclient.dylib.old")))
        XCTAssertNoThrow(try Data("new".utf8).write(to: manifest))
        XCTAssertNoThrow(try SteamInstaller.clearImmutableFlags(in: root.appendingPathComponent("missing")))
    }

    func testBootstrapperTransitionRetriesOnlyOnceThenFailsClosed() throws {
        let root = try scratch()
        let pkg = root.appendingPathComponent("package")
        try Paths.ensureDir(pkg)
        let block = SteamUpdateBlock(files: [root.appendingPathComponent("steam.cfg")])
        let endpoint = "http://127.0.0.1:12345"
        let signed = pkg.appendingPathComponent("steam_client_signed_osx.manifest")
        var passes = 0
        XCTAssertThrowsError(try MacCrab.applyPinnedUpdate(serverURL: endpoint, directory: root, block: block) { args in
            XCTAssertEqual(args, ["-forcesteamupdate", "-forcepackagedownload", "-overridepackageurl", endpoint, "-exitsteam"])
            passes += 1
            try PinnedManifest.text.write(to: signed, atomically: true, encoding: .utf8)
        })
        XCTAssertEqual(passes, 2)
        XCTAssertEqual(MacCrab.requiredChange(for: MacCrab.supportedVersion, in: pkg), .restore)
        XCTAssertFalse(block.enabled)
        try "\"version\" \"99\"".write(to: signed, atomically: true, encoding: .utf8)
        passes = 0
        XCTAssertThrowsError(try MacCrab.applyPinnedUpdate(serverURL: endpoint, directory: root, block: block) { _ in
            passes += 1
        })
        XCTAssertEqual(passes, 1)
        XCTAssertFalse(block.enabled)
    }

    func testUpdateBlockIsIdempotentAndPreservesOtherKeys() throws {
        let root = try scratch()
        let a = root.appendingPathComponent("steam.cfg")
        let b = root.appendingPathComponent("inner/steam.cfg")
        let block = SteamUpdateBlock(files: [a, b])
        let other = "// keep this\r\nOtherSetting=value\r\n"
        try (other + "bootstrapperInhibitUpdateOnLaunch = disable\r\n").write(to: a, atomically: true, encoding: .utf8)
        XCTAssertFalse(block.enabled)
        try block.setEnabled(true)
        try block.setEnabled(true)
        XCTAssertTrue(block.enabled)
        XCTAssertEqual(try String(contentsOf: a, encoding: .utf8), other + "BootStrapperInhibitUpdateOnLaunch=enable\r\n")
        try block.setEnabled(false)
        XCTAssertFalse(block.enabled)
        XCTAssertEqual(try String(contentsOf: a, encoding: .utf8), other)
        XCTAssertFalse(fm.fileExists(atPath: b.path))
    }

    func testUpdateBlockRestoresPriorStateOnFailure() throws {
        let root = try scratch()
        let a = root.appendingPathComponent("steam.cfg")
        let b = root.appendingPathComponent("inner/steam.cfg")
        let block = SteamUpdateBlock(files: [a, b])
        let previous = "BootStrapperInhibitUpdateOnLaunch=enable\nKeep=1\n"
        try previous.write(to: a, atomically: true, encoding: .utf8)
        XCTAssertFalse(block.enabled)
        XCTAssertThrowsError(try block.duringClientChange {
            XCTAssertEqual(try String(contentsOf: a, encoding: .utf8), "Keep=1\n")
            throw StepFailure(step: "Test", detail: "Updater failed")
        })
        XCTAssertEqual(try String(contentsOf: a, encoding: .utf8), previous)
        XCTAssertFalse(fm.fileExists(atPath: b.path))
        try block.duringClientChange {
            XCTAssertFalse(block.enabled)
            try Paths.ensureDir(b.deletingLastPathComponent())
            try "Keep=2\n".write(to: b, atomically: true, encoding: .utf8)
        }
        XCTAssertTrue(block.enabled)
        try block.setEnabled(false)
        XCTAssertEqual(try String(contentsOf: b, encoding: .utf8), "Keep=2\n")
    }

    func testSecondWriteFailureRollsBackFirstFile() throws {
        let root = try scratch()
        let a = root.appendingPathComponent("steam.cfg")
        let other = root.appendingPathComponent("file")
        try Data().write(to: other)
        let block = SteamUpdateBlock(files: [a, other.appendingPathComponent("steam.cfg")])
        XCTAssertThrowsError(try block.setEnabled(true))
        XCTAssertFalse(fm.fileExists(atPath: a.path))
    }

    func testServerServesExactManifestWithQueryString() throws {
        let root = try scratch()
        let data = Data(PinnedManifest.text.utf8)
        try data.write(to: root.appendingPathComponent("steam_client_osx"))
        let server = PackageServer(root: root)
        try server.start()
        defer { server.stop() }
        XCTAssertTrue(server.url.hasPrefix("http://127.0.0.1:"))
        let result = Subprocess.run("/usr/bin/curl", ["--noproxy", "*", "-fsS", "--max-time", "5",
                                                      server.url + "/steam_client_osx?t=42"])
        XCTAssertEqual(result.code, 0, result.stderr)
        XCTAssertEqual(Data(result.stdout.utf8), data)
    }

    // Opt in with a client directory to exercise the real Valve cache without
    // launching Steam, writing to the installation or replacing any manifest.
    func testValveCacheAndStagingWhenRequested() throws {
        guard let path = ProcessInfo.processInfo.environment["MACSTEAM_TEST_CLIENT"] else { return }
        let dir = URL(fileURLWithPath: path)
        let pkg = dir.appendingPathComponent("package")
        let stage = try scratch()
        let before = try fm.contentsOfDirectory(atPath: pkg.path).sorted()
        try MacCrab.verifyClient(in: dir)
        try PackageFetcher.stageFromValve(into: stage, cache: pkg) { print($0) }
        let after = try fm.contentsOfDirectory(atPath: pkg.path).sorted()
        XCTAssertEqual(before, after)
        let files = try fm.contentsOfDirectory(atPath: stage.path)
        XCTAssertFalse(files.contains(where: { $0.hasSuffix(".manifest") || $0.contains("steamchina") }))
        XCTAssertTrue(files.contains(where: { $0.hasPrefix("steam_osx_macos-signed-2.zip") }))
        XCTAssertTrue(files.contains(where: { $0.hasPrefix("bins_client_osx.zip") }))
        XCTAssertEqual(try String(contentsOf: stage.appendingPathComponent("steam_client_osx"), encoding: .utf8),
                       PinnedManifest.text)
        print("Staged and verified \(files.count - MacCrab.manifestNames.count) Valve components")
    }

    func testNeedsActionSuppressesInstallPromptWhenCurrent() {
        XCTAssertFalse(SteamInstaller.needsAction(status: .installed, change: nil))
        XCTAssertFalse(SteamInstaller.needsAction(status: .steamMissing, change: nil))
        XCTAssertFalse(SteamInstaller.needsAction(status: .steamMissing, change: .update))
        XCTAssertTrue(SteamInstaller.needsAction(status: .notInstalled, change: nil))
        XCTAssertTrue(SteamInstaller.needsAction(status: .foreign, change: nil))
        XCTAssertTrue(SteamInstaller.needsAction(status: .outdated(bundled: "0.8.3.18", deployed: "0.8.3.17"), change: nil))
        XCTAssertTrue(SteamInstaller.needsAction(status: .installed, change: .update))
        XCTAssertTrue(SteamInstaller.needsAction(status: .installed, change: .downgrade))
        XCTAssertTrue(SteamInstaller.needsAction(status: .installed, change: .restore))
    }

    func testRuntimeContentDetectsRealChangesAndIgnoresVersionOnlyRebuilds() throws {
        let root = try scratch()
        let bundledDylib = root.appendingPathComponent("bundled/macsteam.dylib")
        let installedDylib = root.appendingPathComponent("installed/macsteam.dylib")
        let bundledSigs = root.appendingPathComponent("bundled/signatures/macos.arm64")
        let installedSigs = root.appendingPathComponent("installed/signatures/macos.arm64")
        let receiptURL = root.appendingPathComponent("config/dylib-install.json")
        try Paths.ensureDir(bundledDylib.deletingLastPathComponent())
        try Paths.ensureDir(installedDylib.deletingLastPathComponent())
        try Paths.ensureDir(bundledSigs)
        try Paths.ensureDir(installedSigs)

        func writeExec(_ data: Data, to url: URL) throws {
            try data.write(to: url)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }

        try writeExec(Data("macsteam-binary-v1".utf8), to: bundledDylib)
        try writeExec(Data("macsteam-binary-v1".utf8), to: installedDylib)
        try Data(#"{"steam_build":"1797911173"}"#.utf8).write(to: bundledSigs.appendingPathComponent("1797911173.json"))
        try Data(#"{"steam_build":"1797911173"}"#.utf8).write(to: installedSigs.appendingPathComponent("1797911173.json"))

        let manifestV1 = MacsteamRuntimeManifest(version: "0.8.3.17", sourceHash: "hash-a")

        // Identical files are current and backfill the receipt.
        XCTAssertTrue(try MacsteamRuntimeContent.isCurrent(
            bundledDylib: bundledDylib,
            bundledSignatures: bundledSigs.deletingLastPathComponent(),
            manifest: manifestV1,
            installedDylib: installedDylib,
            installedSignatures: installedSigs.deletingLastPathComponent(),
            receiptURL: receiptURL
        ))
        MacsteamRuntimeContent.backfillReceiptIfNeeded(
            manifest: manifestV1,
            installedDylib: installedDylib,
            installedSignatures: installedSigs.deletingLastPathComponent(),
            receiptURL: receiptURL
        )
        XCTAssertEqual(MacsteamRuntimeContent.readReceipt(at: receiptURL)?.sourceHash, "hash-a")

        // Version-bump rebuild: different dylib bytes, same sourceHash -> still current (no Update prompt).
        let manifestV2SameSource = MacsteamRuntimeManifest(version: "0.8.3.18", sourceHash: "hash-a")
        try writeExec(Data("macsteam-binary-v2-rebuilt-same-code".utf8), to: bundledDylib)
        XCTAssertTrue(try MacsteamRuntimeContent.isCurrent(
            bundledDylib: bundledDylib,
            bundledSignatures: bundledSigs.deletingLastPathComponent(),
            manifest: manifestV2SameSource,
            installedDylib: installedDylib,
            installedSignatures: installedSigs.deletingLastPathComponent(),
            receiptURL: receiptURL
        ))

        // Real library change: sourceHash changed -> outdated (triggers Update).
        let manifestV2NewCode = MacsteamRuntimeManifest(version: "0.8.3.18", sourceHash: "hash-b")
        XCTAssertFalse(try MacsteamRuntimeContent.isCurrent(
            bundledDylib: bundledDylib,
            bundledSignatures: bundledSigs.deletingLastPathComponent(),
            manifest: manifestV2NewCode,
            installedDylib: installedDylib,
            installedSignatures: installedSigs.deletingLastPathComponent(),
            receiptURL: receiptURL
        ))

        // Signature file change -> outdated even when sourceHash matches.
        try Data(#"{"steam_build":"1797911173","updated":true}"#.utf8)
            .write(to: bundledSigs.appendingPathComponent("1797911173.json"))
        XCTAssertFalse(try MacsteamRuntimeContent.isCurrent(
            bundledDylib: bundledDylib,
            bundledSignatures: bundledSigs.deletingLastPathComponent(),
            manifest: manifestV2SameSource,
            installedDylib: installedDylib,
            installedSignatures: installedSigs.deletingLastPathComponent(),
            receiptURL: receiptURL
        ))

        // Restore signatures, then simulate external tampering of installed dylib -> outdated.
        try Data(#"{"steam_build":"1797911173"}"#.utf8)
            .write(to: bundledSigs.appendingPathComponent("1797911173.json"))
        try writeExec(Data("tampered-binary".utf8), to: installedDylib)
        XCTAssertFalse(try MacsteamRuntimeContent.isCurrent(
            bundledDylib: bundledDylib,
            bundledSignatures: bundledSigs.deletingLastPathComponent(),
            manifest: manifestV2SameSource,
            installedDylib: installedDylib,
            installedSignatures: installedSigs.deletingLastPathComponent(),
            receiptURL: receiptURL
        ))

        // Non-executable installed dylib -> outdated.
        try writeExec(Data("macsteam-binary-v1".utf8), to: bundledDylib)
        try writeExec(Data("macsteam-binary-v1".utf8), to: installedDylib)
        try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: installedDylib.path)
        XCTAssertFalse(try MacsteamRuntimeContent.isCurrent(
            bundledDylib: bundledDylib,
            bundledSignatures: bundledSigs.deletingLastPathComponent(),
            manifest: manifestV1,
            installedDylib: installedDylib,
            installedSignatures: installedSigs.deletingLastPathComponent(),
            receiptURL: receiptURL
        ))
    }
}
