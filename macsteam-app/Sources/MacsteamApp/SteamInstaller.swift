// Steam.app installer
import CryptoKit
import Foundation

struct MacsteamRuntimeManifest: Codable, Equatable, Sendable {
    let version: String
    let sourceHash: String
}

struct MacsteamInstallReceipt: Codable, Equatable, Sendable {
    let version: String
    let sourceHash: String
    let dylibFingerprint: String
    let signaturesHash: String
}

enum MacsteamRuntimeContent {
    static let manifestFileName = "macsteam-runtime-manifest.json"
    static var defaultReceiptURL: URL {
        Paths.configDir.appendingPathComponent("dylib-install.json")
    }

    private struct CacheKey: Hashable {
        let path: String
        let size: UInt64
        let modified: TimeInterval
    }

    private static let cacheLock = NSLock()
    private nonisolated(unsafe) static var fingerprintCache: [CacheKey: String] = [:]

    static func readManifest(in resources: URL? = Bundle.main.resourceURL) -> MacsteamRuntimeManifest? {
        guard let resources else { return nil }
        let url = resources.appendingPathComponent(manifestFileName)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(MacsteamRuntimeManifest.self, from: data)
    }

    static func readReceipt(at url: URL = defaultReceiptURL) -> MacsteamInstallReceipt? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(MacsteamInstallReceipt.self, from: data)
    }

    static func directoryHash(_ directory: URL) -> String? {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: directory.path, isDirectory: &isDir), isDir.boolValue else {
            return nil
        }
        let basePath = directory.standardizedFileURL.path
        let prefix = basePath.hasSuffix("/") ? basePath : basePath + "/"
        guard let enumerator = fm.enumerator(
            at: directory.standardizedFileURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsPackageDescendants]
        ) else { return nil }
        var files: [(String, URL)] = []
        while let url = enumerator.nextObject() as? URL {
            guard url.lastPathComponent != ".DS_Store",
                  (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
                continue
            }
            let stdPath = url.standardizedFileURL.path
            guard stdPath.hasPrefix(prefix) else { continue }
            let rel = String(stdPath.dropFirst(prefix.count))
            files.append((rel, url))
        }
        guard !files.isEmpty else { return nil }
        files.sort { $0.0 < $1.0 }
        var hasher = SHA256()
        for (rel, url) in files {
            guard let data = try? Data(contentsOf: url) else { return nil }
            hasher.update(data: Data(rel.utf8))
            hasher.update(data: Data([0]))
            hasher.update(data: Data(String(data.count).utf8))
            hasher.update(data: Data([0]))
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Zero out Mach-O LC_UUID (cmd == 0x1b, 16 bytes) in single-arch or universal
    /// binaries so non-functional linker UUID churn never triggers a false update.
    static func zeroMachOUUID(_ data: inout Data) {
        func readU32(_ offset: Int, bigEndian: Bool) -> UInt32? {
            guard offset >= 0, offset + 4 <= data.count else { return nil }
            let raw = data.subdata(in: offset..<(offset + 4)).withUnsafeBytes { $0.load(as: UInt32.self) }
            return bigEndian ? UInt32(bigEndian: raw) : UInt32(littleEndian: raw)
        }
        func patchSlice(base: Int, length: Int) {
            guard length >= 32, let magic = readU32(base, bigEndian: false) else { return }
            let is64 = magic == 0xfeedfacf || magic == 0xcffaedfe
            let is32 = magic == 0xfeedface || magic == 0xcefaedfe
            guard is64 || is32 else { return }
            let bigEndian = magic == 0xcffaedfe || magic == 0xcefaedfe
            guard let ncmds = readU32(base + 16, bigEndian: bigEndian) else { return }
            var cursor = base + (is64 ? 32 : 28)
            let limit = min(data.count, base + length)
            for _ in 0..<ncmds {
                guard cursor + 8 <= limit,
                      let cmd = readU32(cursor, bigEndian: bigEndian),
                      let cmdsize = readU32(cursor + 4, bigEndian: bigEndian),
                      cmdsize >= 8, cursor + Int(cmdsize) <= limit else { break }
                if cmd == 0x1b, cmdsize >= 24 {
                    data.replaceSubrange((cursor + 8)..<(cursor + 24), with: repeatElement(UInt8(0), count: 16))
                }
                cursor += Int(cmdsize)
            }
        }
        guard let magic = readU32(0, bigEndian: true) else { return }
        if magic == 0xcafebabe {
            guard let nfat = readU32(4, bigEndian: true) else { return }
            for i in 0..<Int(nfat) {
                let entry = 8 + i * 20
                guard let offset = readU32(entry + 8, bigEndian: true),
                      let size = readU32(entry + 12, bigEndian: true) else { break }
                patchSlice(base: Int(offset), length: Int(size))
            }
        } else {
            patchSlice(base: 0, length: data.count)
        }
    }

    static func computeFingerprintHex(_ url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        let magic = data.prefix(4).map { String(format: "%02x", $0) }.joined()
        let executable = ["cffaedfe", "feedfacf", "cefaedfe", "feedface", "cafebabe", "bebafeca", "cafebabf", "bfbafeca"].contains(magic)
        let digest: SHA256.Digest
        if !executable {
            digest = SHA256.hash(data: data)
        } else {
            let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: directory) }
            let copy = directory.appendingPathComponent("macsteam.dylib")
            try data.write(to: copy)
            _ = Subprocess.run("/usr/bin/codesign", ["--remove-signature", copy.path])
            _ = Subprocess.run("/usr/bin/strip", ["-S", "-x", copy.path])
            var stripped = try Data(contentsOf: copy)
            zeroMachOUUID(&stripped)
            digest = SHA256.hash(data: stripped)
        }
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    static func dylibFingerprintHex(_ url: URL) throws -> String {
        let attrs = try FileManager.default.attributesOfItem(atPath: url.path)
        let size = (attrs[.size] as? NSNumber)?.uint64Value ?? 0
        let modified = (attrs[.modificationDate] as? Date)?.timeIntervalSinceReferenceDate ?? 0
        let key = CacheKey(path: url.standardizedFileURL.path, size: size, modified: modified)
        cacheLock.lock()
        if let cached = fingerprintCache[key] {
            cacheLock.unlock()
            return cached
        }
        cacheLock.unlock()
        let computed = try computeFingerprintHex(url)
        cacheLock.lock()
        fingerprintCache[key] = computed
        cacheLock.unlock()
        return computed
    }

    static func recordInstall(
        manifest: MacsteamRuntimeManifest?,
        installedDylib: URL = Paths.steamAppInjectedDylib,
        installedSignatures: URL = Paths.signaturesDir,
        receiptURL: URL = defaultReceiptURL
    ) throws {
        guard let manifest else { return }
        let dylibFP = try dylibFingerprintHex(installedDylib)
        let sigsHash = directoryHash(installedSignatures) ?? ""
        let receipt = MacsteamInstallReceipt(
            version: manifest.version,
            sourceHash: manifest.sourceHash,
            dylibFingerprint: dylibFP,
            signaturesHash: sigsHash
        )
        try Paths.ensureDir(receiptURL.deletingLastPathComponent())
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(receipt).write(to: receiptURL, options: .atomic)
    }

    static func backfillReceiptIfNeeded(
        manifest: MacsteamRuntimeManifest?,
        installedDylib: URL = Paths.steamAppInjectedDylib,
        installedSignatures: URL = Paths.signaturesDir,
        receiptURL: URL = defaultReceiptURL
    ) {
        guard manifest != nil, !FileManager.default.fileExists(atPath: receiptURL.path) else { return }
        try? recordInstall(
            manifest: manifest,
            installedDylib: installedDylib,
            installedSignatures: installedSignatures,
            receiptURL: receiptURL
        )
    }

    static func removeReceipt(at url: URL = defaultReceiptURL) {
        try? FileManager.default.removeItem(at: url)
    }

    static func isCurrent(
        bundledDylib: URL,
        bundledSignatures: URL?,
        manifest: MacsteamRuntimeManifest?,
        installedDylib: URL = Paths.steamAppInjectedDylib,
        installedSignatures: URL = Paths.signaturesDir,
        receiptURL: URL? = defaultReceiptURL
    ) throws -> Bool {
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: installedDylib.path) else { return false }

        let bundledSigHash = bundledSignatures.flatMap { directoryHash($0) }
        let installedSigHash = directoryHash(installedSignatures)
        if let bundledSigHash, installedSigHash != bundledSigHash {
            return false
        }

        if fm.contentsEqual(atPath: bundledDylib.path, andPath: installedDylib.path) {
            return true
        }

        let installedFP = try dylibFingerprintHex(installedDylib)
        if let manifest, let receiptURL, let receipt = readReceipt(at: receiptURL),
           receipt.dylibFingerprint == installedFP,
           (bundledSigHash == nil || receipt.signaturesHash == installedSigHash) {
            return receipt.sourceHash == manifest.sourceHash
        }

        let bundledFP = try dylibFingerprintHex(bundledDylib)
        return bundledFP == installedFP
    }
}

enum SteamInstaller {

    enum Status: Equatable {
        case notInstalled          // pristine Valve bundle
        case installed             // macsteam injected, runtime stripped
        case outdated(bundled: String, deployed: String) // dylib needs update
        case steamMissing          // /Applications/Steam.app absent
        case foreign               // patched by something else (unknown state)
    }

    struct PermissionDenied: Error {}

    // MARK: - Status

    static func isDeployed(_ status: Status) -> Bool {
        switch status {
        case .installed, .outdated: return true
        default: return false
        }
    }

    static func needsAction(status: Status, change: MacCrab.Change?) -> Bool {
        guard status != .steamMissing else { return false }
        if change != nil { return true }
        switch status {
        case .installed: return false
        case .notInstalled, .foreign, .outdated: return true
        case .steamMissing: return false
        }
    }

    static func installTitle(status: Status, change: MacCrab.Change?) -> String {
        if status == .steamMissing { return "Install" }
        if let change { return change.rawValue }
        switch status {
        case .installed: return "Reinstall"
        case .outdated: return "Update"
        default: return "Install"
        }
    }

    static func status() -> Status {
        let fm = FileManager.default
        guard fm.fileExists(atPath: Paths.steamApp.path) else { return .steamMissing }

        let dylibPresent = fm.fileExists(atPath: Paths.steamAppInjectedDylib.path)
        let insertsUs = insertedLibraries().contains(Paths.steamAppInjectedDylib.path)

        if dylibPresent && insertsUs {
            if let bundledDylib = Bundle.main.url(forResource: "macsteam", withExtension: "dylib") {
                let bundledSignatures = Bundle.main.url(forResource: "signatures", withExtension: nil)
                let manifest = MacsteamRuntimeContent.readManifest()
                let current = (try? MacsteamRuntimeContent.isCurrent(
                    bundledDylib: bundledDylib,
                    bundledSignatures: bundledSignatures,
                    manifest: manifest
                )) ?? false
                if current {
                    MacsteamRuntimeContent.backfillReceiptIfNeeded(manifest: manifest)
                    return .installed
                }
                let bundled = bundledDylibVersion() ?? manifest?.version ?? ""
                let deployed = MacsteamRuntimeContent.readReceipt()?.version ?? deployedDylibVersion() ?? ""
                return .outdated(bundled: bundled, deployed: deployed)
            }
            return .installed
        }
        if lsEnvironmentInsert() != nil { return .foreign }
        return .notInstalled
    }

    static func bundledDylibVersion() -> String? {
        guard let url = Bundle.main.url(forResource: "macsteam.dylib", withExtension: "version") else {
            return nil
        }
        return try? String(contentsOf: url, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func deployedDylibVersion() -> String? {
        let url = Paths.configDir.appendingPathComponent("dylib.version")
        return try? String(contentsOf: url, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static let updateBlock = SteamUpdateBlock(files: [Paths.steamCfgRoot, Paths.steamCfgInner])

    static func updateBlockEnabled() -> Bool { updateBlock.enabled }

    // MARK: - Install

    static func install(sourceDylib: URL) throws {
        let fm = FileManager.default
        guard fm.fileExists(atPath: Paths.steamApp.path) else {
            throw StepFailure(step: "Locate Steam", detail: "/Applications/Steam.app not found. Install Steam first.")
        }
        guard fm.fileExists(atPath: sourceDylib.path) else {
            throw StepFailure(step: "Locate payload", detail: "Bundled macsteam.dylib is missing.")
        }
        try ensureModifiable()

        try MacCrab.validateTarget()
        Subprocess.killSteam()
        try MacCrab.verifyClient()
        try enableUpdateBlock()

        do {
            if fm.fileExists(atPath: Paths.steamAppInjectedDylib.path) {
                try fm.removeItem(at: Paths.steamAppInjectedDylib)
            }
            try fm.copyItem(at: sourceDylib, to: Paths.steamAppInjectedDylib)

            // Write the deployed version so update checks can compare against it.
            if let version = bundledDylibVersion() {
                try? Paths.ensureDir(Paths.configDir)
                let versionFile = Paths.configDir.appendingPathComponent("dylib.version")
                try? version.write(to: versionFile, atomically: true, encoding: .utf8)
            }
        } catch {
            throw StepFailure(step: "Copy payload", detail: error.localizedDescription)
        }

        try deploySignatures()

        try plistSet(":LSEnvironment:DYLD_INSERT_LIBRARIES", mergedInsertList())

        // Sign inner-to-outer so each seal covers the one below.
        try adhocSign(Paths.steamAppInjectedDylib)
        try adhocSign(Paths.steamAppExecutable)
        try adhocSign(Paths.steamApp)

        try? MacsteamRuntimeContent.recordInstall(manifest: MacsteamRuntimeContent.readManifest())

        try? HubcapStoreBridge.enableCEFDebugging(in: Paths.innerClientMacOS)
        if let executable = Bundle.main.executableURL {
            try? Paths.ensureDir(Paths.configDir)
            try? executable.path.write(to: Paths.configDir.appendingPathComponent("hubcap-bridge.path"),
                                       atomically: true, encoding: .utf8)
        }

        registerBundle()
    }

    // MARK: - Update block (steam.cfg)

    static func enableUpdateBlock() throws { try updateBlock.setEnabled(true) }
    static func disableUpdateBlock() throws { try updateBlock.setEnabled(false) }

    // MARK: - LSEnvironment read

    static func lsEnvironmentInsert() -> String? {
        guard let data = try? Data(contentsOf: Paths.steamAppInfoPlist),
              let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
              let env = plist["LSEnvironment"] as? [String: Any],
              let raw = env["DYLD_INSERT_LIBRARIES"] as? String else { return nil }
        let v = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return v.isEmpty ? nil : v
    }

    private static func insertedLibraries() -> [String] {
        lsEnvironmentInsert()?.split(separator: ":").map(String.init) ?? []
    }

    private static func mergedInsertList() -> String {
        let ours = Paths.steamAppInjectedDylib.path
        let existing = insertedLibraries().filter {
            $0 != ours && FileManager.default.fileExists(atPath: $0)
        }
        // Place macsteam last so dyld binds Steam Helper's open/openat/fopen to
        // macsteam first; macsteam chains to earlier interposers (e.g. NotProton).
        return (existing + [ours]).joined(separator: ":")
    }

    // MARK: - Shell primitives

    private static func plistSet(_ keyPath: String, _ value: String) throws {
        let set = Subprocess.run("/usr/libexec/PlistBuddy",
                      ["-c", "Set \(keyPath) \(value)", Paths.steamAppInfoPlist.path])
        if set.code != 0 {
            let add = Subprocess.run("/usr/libexec/PlistBuddy",
                          ["-c", "Add \(keyPath) string \(value)", Paths.steamAppInfoPlist.path])
            if add.code != 0 {
                throw StepFailure(step: "Patch Info.plist", detail: add.stderr.isEmpty ? set.stderr : add.stderr)
            }
        }
    }

    private static func adhocSign(_ url: URL) throws {
        let out = Subprocess.run("/usr/bin/codesign", ["-f", "-s", "-", url.path])
        if out.code != 0 {
            throw StepFailure(step: "Sign \(url.lastPathComponent)", detail: out.stderr)
        }
    }

    private static func registerBundle() {
        let lsregister = "/System/Library/Frameworks/CoreServices.framework/Frameworks/"
            + "LaunchServices.framework/Support/lsregister"
        _ = Subprocess.run(lsregister, ["-f", Paths.steamApp.path])
    }

    // MARK: - Signatures

    private static func deploySignatures() throws {
        guard let bundledSigs = Bundle.main.url(forResource: "signatures", withExtension: nil) else {
            throw StepFailure(step: "Deploy signatures", detail: "Bundled signatures missing from app.")
        }
        let dest = Paths.signaturesDir
        let fm = FileManager.default
        if fm.fileExists(atPath: dest.path) {
            try fm.removeItem(at: dest)
        }
        try Paths.ensureDir(dest)
        let enumerator = fm.enumerator(at: bundledSigs, includingPropertiesForKeys: nil)
        while let src = enumerator?.nextObject() as? URL {
            guard src.hasDirectoryPath == false else { continue }
            let rel = src.path.replacingOccurrences(of: bundledSigs.path + "/", with: "")
            let target = dest.appendingPathComponent(rel)
            try Paths.ensureDir(target.deletingLastPathComponent())
            if fm.fileExists(atPath: target.path) {
                try fm.removeItem(at: target)
            }
            try fm.copyItem(at: src, to: target)
        }
    }

    // MARK: - Preflight

    // An update blocker that sets the user-immutable flag stops Steam's updater
    // from saving the manifest or renaming steamclient.dylib; it then reverts.
    static func clearImmutableFlags(in directory: URL = Paths.innerClientMacOS) throws {
        guard FileManager.default.fileExists(atPath: directory.path) else { return }
        let out = Subprocess.run("/usr/bin/chflags", ["-R", "nouchg", directory.path])
        guard out.code == 0 else {
            let detail = out.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw StepFailure(step: "Prepare Steam client",
                              detail: detail.isEmpty ? "chflags exit \(out.code)" : detail)
        }
    }

    static func ensureModifiable() throws {
        let probe = Paths.steamApp
            .appendingPathComponent("Contents/MacOS/.macsteam-write-probe")
        let fm = FileManager.default
        do {
            try Data().write(to: probe, options: .atomic)
            try? fm.removeItem(at: probe)
        } catch let e as NSError
            where e.domain == NSCocoaErrorDomain
               && (e.code == NSFileWriteNoPermissionError || e.code == NSFileWriteVolumeReadOnlyError) {
            throw PermissionDenied()
        } catch {
            throw StepFailure(step: "Check Steam.app access", detail: error.localizedDescription)
        }
        try clearImmutableFlags()
    }
}

// Steam reads two config locations. Change just the launch-update setting,
// and restore the original files if either write or the forced update fails.
struct SteamUpdateBlock: Sendable {
    let files: [URL]
    private let key = "BootStrapperInhibitUpdateOnLaunch"

    private func value(_ line: Substring) -> String? {
        let parts = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
        guard parts.count == 2,
              parts[0].trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(key) == .orderedSame
        else { return nil }
        return parts[1].trimmingCharacters(in: .whitespaces).lowercased()
    }

    var enabled: Bool {
        files.allSatisfy { url in
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { return false }
            let values = text.split(whereSeparator: \.isNewline).compactMap(value)
            return !values.isEmpty && values.allSatisfy { $0 == "enable" }
        }
    }

    private func read(_ url: URL) throws -> String? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try String(contentsOf: url, encoding: .utf8)
    }

    private func write(_ content: String?, to url: URL) throws {
        if let content {
            try Paths.ensureDir(url.deletingLastPathComponent())
            try content.write(to: url, atomically: true, encoding: .utf8)
        } else if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    private func edit(_ text: String?, enabled: Bool) -> String? {
        var result = ""
        let input = text ?? ""
        input.enumerateSubstrings(in: input.startIndex..., options: .byLines) { _, range, full, _ in
            if value(input[range]) == nil { result += input[full] }
        }
        if enabled {
            let newline = input.contains("\r\n") ? "\r\n" : "\n"
            if let last = result.last, !last.isNewline { result += newline }
            result += "\(key)=enable\(newline)"
        }
        return result.isEmpty && text != "" ? nil : result
    }

    func setEnabled(_ enabled: Bool) throws {
        try apply(enabled)
    }

    func duringClientChange(_ change: () throws -> Void) throws {
        try apply(true, suspend: true, change: change)
    }

    private func apply(_ enabled: Bool, suspend: Bool = false, change: () throws -> Void = {}) throws {
        let originals = try files.map { ($0, try read($0)) }
        func update(_ block: Bool) throws {
            for url in files {
                let current = try read(url)
                let next = edit(current, enabled: block)
                if next != current { try write(next, to: url) }
            }
        }
        do {
            if suspend {
                try update(false)
                try change()
            }
            try update(enabled)
        } catch {
            var failures: [String] = []
            for (url, text) in originals {
                do {
                    if try read(url) != text { try write(text, to: url) }
                } catch { failures.append(error.localizedDescription) }
            }
            if !failures.isEmpty {
                throw StepFailure(step: "Restore steam.cfg",
                                  detail: "\(error.localizedDescription) \(failures.joined(separator: " "))")
            }
            throw error
        }
    }
}
