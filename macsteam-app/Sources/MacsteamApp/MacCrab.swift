// Keep the installer and the manifest reader in src/core/steam_build.c in sync.
import Foundation
import CryptoKit

enum MacCrab {
    static let supportedVersion = PinnedManifest.version

    enum Change: String, Sendable {
        case update = "Update"
        case downgrade = "Downgrade"
        case restore = "Restore"

        static func required(for current: UInt64?) -> Change? {
            guard let current else { return .restore }
            if current == supportedVersion { return nil }
            return current < supportedVersion ? .update : .downgrade
        }
    }

    static let manifestNames = [
        "steam_client_signed-2_osx.manifest",
        "steam_client_signed_osx.manifest",
        "steam_client_osx.manifest",
    ]

    static func detectedVersion(in directory: URL = Paths.packageDir) -> UInt64? {
        for name in manifestNames {
            let url = directory.appendingPathComponent(name)
            if !FileManager.default.fileExists(atPath: url.path) { continue }
            // A broken signed manifest must not expose an older plain one.
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
            return parseVersion(text)
        }
        return nil
    }

    static func parseVersion(_ text: String) -> UInt64? {
        for line in text.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("\"version\"") else { continue }
            let fields = trimmed.split(separator: "\"", omittingEmptySubsequences: false)
            guard fields.count == 5, fields[1] == "version",
                  fields[2].allSatisfy(\.isWhitespace), fields[4].isEmpty,
                  let value = UInt64(fields[3]), value > 0, String(value) == fields[3] else { return nil }
            return value
        }
        return nil
    }

    // Never offer a build whose matching profile was omitted from the app.
    static func validateTarget(signatures: URL? = Bundle.main.url(forResource: "signatures", withExtension: nil)) throws {
        let profile = signatures?.appendingPathComponent("macos.arm64/\(supportedVersion).json")
        guard parseVersion(PinnedManifest.text) == supportedVersion,
              let profile, let data = try? Data(contentsOf: profile),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["steam_build"] as? String == String(supportedVersion),
              json["platform"] as? String == "macos", json["arch"] as? String == "arm64",
              let entries = json["signatures"] as? [[String: Any]], !entries.isEmpty else {
            throw StepFailure(step: "Check Steam compatibility",
                              detail: "The manifest or signatures for Steam \(supportedVersion) are missing or invalid. Download a fresh copy of macSteam Config.")
        }
    }

    // The Valve bootstrapper can record a first installation as "signed".
    // The installed client uses "signed-2" and otherwise tries to update again.
    static func hasInstallRecord(in package: URL) -> Bool {
        let manifest = package.appendingPathComponent(manifestNames[0])
        let record = manifest.deletingPathExtension().appendingPathExtension("installed")
        guard let text = try? String(contentsOf: manifest, encoding: .utf8),
              parseVersion(text) == supportedVersion,
              let contents = try? String(contentsOf: record, encoding: .utf8) else { return false }
        return contents.contains("\nsteamclient.dylib,") && contents.contains("\nsteam_osx,")
    }

    static func requiredChange(for current: UInt64?, in package: URL = Paths.packageDir) -> Change? {
        if let change = Change.required(for: current) { return change }
        return hasInstallRecord(in: package) ? nil : .restore
    }

    static func verifyClient(in directory: URL = Paths.innerClientMacOS) throws {
        guard hasInstallRecord(in: directory.appendingPathComponent("package")),
              let data = try? Data(contentsOf: directory.appendingPathComponent("steamclient.dylib"),
                                   options: .mappedIfSafe),
              SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == PinnedManifest.clientSHA256 else {
            throw StepFailure(step: "Verify Steam build",
                              detail: "Could not verify Steam \(supportedVersion). Quit Steam, opt out of Steam Beta if enabled, then use Repair in macSteam Config and try again.")
        }
    }

    // MARK: - Client update / downgrade

    static func pinToSupported(progress: (@Sendable (String) -> Void)? = nil) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: Paths.steamAppExecutable.path) else {
            throw StepFailure(step: "Locate Steam", detail: "/Applications/Steam.app not found.")
        }
        try validateTarget()
        try SteamInstaller.ensureModifiable()

        // The updater alone writes the installed manifest. A failed download or
        // a busy port must leave both Steam and its current build record alone.
        let stage = fm.temporaryDirectory.appendingPathComponent("macsteam-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stage, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: stage) }
        try PackageFetcher.stageFromValve(into: stage, progress: progress)
        let server = PackageServer(root: stage)
        try server.start()
        defer { server.stop() }

        progress?("Stopping Steam")
        killSteam()
        try applyPinnedUpdate(serverURL: server.url, progress: progress) { args in
            let result = Subprocess.run(Paths.steamAppExecutable.path, args)
            // Steam can relaunch even with -exitsteam, and can return 254 on success.
            killSteam()
            guard result.code != -1 else {
                throw StepFailure(step: "Run Steam updater", detail: result.stderr)
            }
        }
    }

    static func applyPinnedUpdate(serverURL: String, directory: URL = Paths.innerClientMacOS,
                                  block: SteamUpdateBlock = SteamInstaller.updateBlock,
                                  progress: (@Sendable (String) -> Void)? = nil,
                                  run: ([String]) throws -> Void) throws {
        let package = directory.appendingPathComponent("package")
        let args = ["-forcesteamupdate", "-forcepackagedownload",
                    "-overridepackageurl", serverURL, "-exitsteam"]
        try block.duringClientChange {
            progress?("Installing Steam \(supportedVersion)")
            try run(args)
            if !hasInstallRecord(in: package), detectedVersion(in: package) == supportedVersion {
                progress?("Finishing Steam installation")
                try run(args)
            }
            progress?("Verifying Steam \(supportedVersion)")
            try verifyClient(in: directory)
        }
        progress?("Steam client updates blocked")
    }

    // MARK: - Stock repair (clean bundle + pinned build)

    static func repairToStock(progress: (@Sendable (String) -> Void)? = nil) throws {
        try validateTarget()
        if steamIsRunning() {
            progress?("Quitting Steam so it can be repaired")
            killSteam()
        }
        try SteamBundleInstaller.downloadAndReplace(progress: progress)
        try pinToSupported(progress: progress)
        progress?("Steam has been repaired")
    }

    // MARK: - Uninstall (clean bundle, no pin)

    static func uninstallToStock(progress: (@Sendable (String) -> Void)? = nil) throws {
        if steamIsRunning() {
            progress?("Quitting Steam so it can be removed")
            killSteam()
        }

        try SteamBundleInstaller.downloadAndReplace(progress: progress)

        progress?("Clearing macSteam settings")
        try SteamInstaller.disableUpdateBlock()
        MacsteamRuntimeContent.removeReceipt()
        try? FileManager.default.removeItem(at: Paths.configDir.appendingPathComponent("dylib.version"))

        progress?("macSteam has been removed")
    }

    // MARK: - Install preflight

    static func ensurePristineBundle(progress: (@Sendable (String) -> Void)? = nil) throws {
        if SteamBundleInstaller.isPristineValveBundle(Paths.steamApp) { return }
        if SteamBundleInstaller.hasLoadableInjectedLibraries(Paths.steamApp) { return }
        if steamIsRunning() {
            progress?("Quitting Steam")
            killSteam()
        }
        try SteamBundleInstaller.downloadAndReplace(progress: progress)
    }

    // MARK: - Launch

    private static func killSteam() {
        Subprocess.killSteam()
        Thread.sleep(forTimeInterval: 0.5)
    }

    private static func steamIsRunning() -> Bool {
        Subprocess.run("/usr/bin/pgrep", ["-x", "steam_osx"]).code == 0
    }
}
