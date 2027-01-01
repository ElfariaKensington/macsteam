import CryptoKit
import Foundation

public struct RuntimeManifest: Codable, Equatable, Sendable {
    public let version: String
    public let sourceHash: String

    public init(version: String, sourceHash: String) {
        self.version = version
        self.sourceHash = sourceHash
    }
}

public struct RuntimeInstallReceipt: Codable, Equatable, Sendable {
    public let version: String
    public let sourceHash: String
    public let files: [String: String]

    public init(version: String, sourceHash: String, files: [String: String]) {
        self.version = version
        self.sourceHash = sourceHash
        self.files = files
    }
}

public enum RuntimeContent {
    public static let runtimeFiles = ["cloud_redirect.dylib", "cloud_redirect_credentials"]
    public static let manifestFileName = "runtime-manifest.json"
    public static var defaultReceiptURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/CloudRedirect/runtime-install.json")
    }

    public static func registered(in plist: [String: Any]) -> Bool {
        let environment = plist["LSEnvironment"] as? [String: Any]
        let libraries = environment?["DYLD_INSERT_LIBRARIES"] as? String ?? ""
        return libraries.split(separator: ":").contains { String($0) == RuntimeInstaller.runtime.path }
    }

    // A status file survives a crash, restart or uninstall. Only show it for
    // the process that produced it, even when macOS has reused the same PID.
    public static func sessionMessage(_ status: [String: Any], modified: Date?,
                                      pid: Int32?, launched: Date?) -> String {
        guard let pid, pid > 0 else { return "Steam is closed." }
        guard let modified, let launched, modified >= launched,
              (status["pid"] as? NSNumber)?.int32Value == pid,
              let active = status["active"] as? Bool else {
            return "Waiting for CloudRedirect to report its status in this Steam session."
        }
        if let text = status["message"] as? String, !text.isEmpty { return text }
        return active ? "CloudRedirect is active." : "CloudRedirect is inactive."
    }

    public static func readManifest(in resources: URL = RuntimeInstaller.resources) -> RuntimeManifest? {
        let url = resources.appendingPathComponent(manifestFileName)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(RuntimeManifest.self, from: data)
    }

    public static func readReceipt(at url: URL = defaultReceiptURL) -> RuntimeInstallReceipt? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(RuntimeInstallReceipt.self, from: data)
    }

    public static func recordInstall(
        resources: URL = RuntimeInstaller.resources,
        installed: URL = RuntimeInstaller.executableDirectory,
        receiptURL: URL = defaultReceiptURL
    ) throws {
        guard let manifest = readManifest(in: resources) else { return }
        var hashes: [String: String] = [:]
        for name in runtimeFiles {
            hashes[name] = try fingerprintHex(installed.appendingPathComponent(name))
        }
        let receipt = RuntimeInstallReceipt(version: manifest.version, sourceHash: manifest.sourceHash, files: hashes)
        let directory = receiptURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(receipt).write(to: receiptURL, options: .atomic)
    }

    public static func backfillReceiptIfNeeded(
        resources: URL = RuntimeInstaller.resources,
        installed: URL = RuntimeInstaller.executableDirectory,
        receiptURL: URL = defaultReceiptURL
    ) {
        guard !FileManager.default.fileExists(atPath: receiptURL.path) else { return }
        try? recordInstall(resources: resources, installed: installed, receiptURL: receiptURL)
    }

    public static func removeReceipt(at url: URL = defaultReceiptURL) {
        try? FileManager.default.removeItem(at: url)
    }

    public static func fingerprintHex(_ url: URL) throws -> String {
        try fingerprint(url).map { String(format: "%02x", $0) }.joined()
    }

    /// Zero out Mach-O LC_UUID (cmd == 0x1b, 16 bytes) in single-arch or fat binaries
    /// so non-functional linker UUID churn never masquerades as a real runtime change.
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

    public static func fingerprint(_ url: URL) throws -> Data {
        let data = try Data(contentsOf: url)
        let magic = data.prefix(4).map { String(format: "%02x", $0) }.joined()
        let executable = ["cffaedfe", "feedfacf", "cefaedfe", "feedface", "cafebabe", "bebafeca", "cafebabf", "bfbafeca"].contains(magic)
        if !executable { return Data(SHA256.hash(data: data)) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let copy = directory.appendingPathComponent("payload")
        try data.write(to: copy)
        // Re-signing and debug-symbol or UUID churn must not count as a content update.
        _ = try RuntimeInstaller.run(URL(fileURLWithPath: "/usr/bin/codesign"), ["--remove-signature", copy.path])
        _ = try? RuntimeInstaller.run(URL(fileURLWithPath: "/usr/bin/strip"), ["-S", "-x", copy.path])
        var stripped = try Data(contentsOf: copy)
        zeroMachOUUID(&stripped)
        return Data(SHA256.hash(data: stripped))
    }

    public static func current(
        resources: URL = RuntimeInstaller.resources,
        installed: URL = RuntimeInstaller.executableDirectory,
        receiptURL: URL? = defaultReceiptURL
    ) throws -> Bool {
        let fm = FileManager.default
        for name in runtimeFiles {
            let target = installed.appendingPathComponent(name)
            guard fm.isExecutableFile(atPath: target.path) else { return false }
        }
        let allByteEqual = runtimeFiles.allSatisfy { name in
            fm.contentsEqual(
                atPath: resources.appendingPathComponent(name).path,
                andPath: installed.appendingPathComponent(name).path
            )
        }
        if allByteEqual { return true }

        var installedFingerprints: [String: String] = [:]
        for name in runtimeFiles {
            installedFingerprints[name] = try fingerprintHex(installed.appendingPathComponent(name))
        }

        if let receiptURL,
           let manifest = readManifest(in: resources),
           let receipt = readReceipt(at: receiptURL),
           receipt.files == installedFingerprints {
            return receipt.sourceHash == manifest.sourceHash
        }

        for name in runtimeFiles {
            let sourceHex = try fingerprintHex(resources.appendingPathComponent(name))
            if sourceHex != installedFingerprints[name] { return false }
        }
        return true
    }
}
