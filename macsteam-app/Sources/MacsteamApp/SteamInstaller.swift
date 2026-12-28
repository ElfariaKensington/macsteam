// Steam.app installer
import Foundation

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
            let bundled = bundledDylibVersion()
            let deployed = deployedDylibVersion()
            if let bundled, let deployed, bundled != deployed {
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
        let out = Subprocess.run("/usr/libexec/PlistBuddy",
                      ["-c", "Print :LSEnvironment:DYLD_INSERT_LIBRARIES", Paths.steamAppInfoPlist.path])
        guard out.code == 0 else { return nil }
        let v = out.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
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
