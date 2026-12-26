import Foundation
import CloudRedirectSupport

extension NativeBackend {
    func manifestSettings() -> [String: Any] {
        ["enabled": config["manifest_pinning"] as? Bool ?? false, "autoComment": config["auto_comment"] as? Bool ?? true, "pinnedApps": config["pinned_apps"] as? [Int] ?? []]
    }
    func manifestApps() -> [[String: Any]] {
        let result = disk.scriptInventory(cache: cache)
        Task { await resolveNames(Set(result.map { number($0, "appId") })); store.manifestGames = result.map { var row = $0; row["name"] = gameName(number(row, "appId")); return row } }
        return result
    }
    func scanOrphans() -> [[String: Any]] {
        disk.unreferencedFiles(account: account.id, cache: cache)
    }
    var archive: SaveArchive { SaveArchive(disk: disk, accountID: account.id) }
    func listBackups() -> [[String: Any]] { archive.listBackups() }
    func validBackup(_ path: String) throws -> URL { try archive.validBackup(path) }
    func restoreBackup(_ path: String) throws -> String {
        let result = try archive.restoreBackup(path)
        store.refreshGames()
        return result
    }
    func deleteBackup(_ path: String) throws { try archive.deleteBackup(path) }
    func deleteAppData(_ id: Int) async throws {
        try checkContext()
        let files = archive
        let sources = try await Task.detached { try files.create(id, allowEmpty: true) }.value
        try checkContext()
        guard account.id == files.accountID else { throw CloudSettingsChanged() }
        if remoteIDs.contains(id) { _ = try await command(["delete-remote-app", provider, account.id, String(id)]).json() }
        for source in sources where FileManager.default.fileExists(atPath: source.path) { try FileManager.default.removeItem(at: source) }
        remoteIDs.remove(id); await readLibrary()
    }
}

extension NativeStorage {
    func scriptInventory(cache: [String: [String: Any]]) -> [[String: Any]] {
        let directory = steam.appendingPathComponent("config/stplug-in")
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        let pattern = try! NSRegularExpression(pattern: #"setManifestid\s*\(\s*[0-9]+\s*,\s*"[0-9]+""#, options: .caseInsensitive)
        let result: [[String: Any]] = files.compactMap { file in
            guard file.pathExtension == "lua", let id = Int(file.deletingPathExtension().lastPathComponent),
                  (1...0xffffff).contains(id), size(file) <= 4 * 1024 * 1024, contains(directory, file) else { return nil }
            let text = self.text(file).split(separator: "\n").map { $0.components(separatedBy: "--").first ?? "" }.joined(separator: "\n")
            return ["appId": id, "name": cache[String(id)]?["name"] as? String ?? "Unknown game", "pins": pattern.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text))]
        }
        return result
    }
    func unreferencedFiles(account: String, cache: [String: [String: Any]]) -> [[String: Any]] {
        guard !account.isEmpty else { return [] }
        return self.directories(self.storage.appendingPathComponent(account)).compactMap { directory in
            guard let id = Int(directory.lastPathComponent), id > 0 else { return nil }
            let referenced = Set(self.text(directory.appendingPathComponent("file_tokens.dat")).split(separator: "\n").compactMap { line -> String? in
                let parts = line.split(separator: "\t", maxSplits: 1); return parts.count == 2 ? String(parts[0]) : nil
            })
            let blobs = (try? FileManager.default.contentsOfDirectory(at: directory.appendingPathComponent("blobs"), includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey])) ?? []
            let orphans = blobs.filter {
                let info = try? $0.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                return info?.isRegularFile == true && info?.isSymbolicLink != true && !referenced.contains($0.lastPathComponent) && !["Playtime.bin", "UserGameStats.bin"].contains($0.lastPathComponent)
            }
            guard !orphans.isEmpty else { return nil }
            let bytes = orphans.reduce(Int64(0)) { $0 + self.size($1) }
            return ["appId": id, "name": cache[String(id)]?["name"] as? String ?? "Unknown game", "orphanCount": orphans.count, "orphanSize": bytes, "orphanSizeFormatted": self.formatted(bytes)]
        }
    }
}
