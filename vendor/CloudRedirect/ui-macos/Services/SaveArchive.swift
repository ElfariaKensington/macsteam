import Foundation
import CloudRedirectSupport

struct SaveArchive {
    let disk: NativeStorage
    let accountID: String
    var backupRoot: URL { disk.root.appendingPathComponent("backups").appendingPathComponent(accountID) }

    private func isLink(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true
    }

    func listBackups() -> [[String: Any]] {
        guard !accountID.isEmpty else { return [] }
        return disk.directories(backupRoot).map { directory in
            let undo = disk.json(directory.appendingPathComponent("undo_log.json"))
            let files = disk.regularFiles(directory).filter { $0.lastPathComponent != "undo_log.json" }
            let bytes = files.reduce(Int64(0)) { $0 + disk.size($1) }
            return ["path": directory.path, "name": directory.lastPathComponent, "timestamp": undo["timestamp"] ?? "", "appId": undo["appId"] ?? 0, "accountId": undo["accountId"] ?? accountID, "fileCount": files.count, "totalSize": bytes, "sizeFormatted": disk.formatted(bytes)]
        }
    }
    func validBackup(_ path: String) throws -> URL {
        let url = URL(fileURLWithPath: path)
        guard !accountID.isEmpty, disk.contains(disk.root, backupRoot),
              disk.contains(backupRoot, url), !isLink(url), url.deletingLastPathComponent().standardizedFileURL == backupRoot.standardizedFileURL else { throw AppError.message("Invalid backup path.") }
        return url
    }
    func restoreBackup(_ path: String) throws -> String {
        let backup = try validBackup(path)
        let inventory = backup.appendingPathComponent("undo_log.json")
        guard !isLink(inventory) else { throw AppError.message("Invalid backup inventory.") }
        let undo = disk.json(inventory)
        guard let operations = undo["operations"] as? [[String: Any]], string(undo, "accountId") == accountID, number(undo, "appId") > 0 else { throw AppError.message("Cannot read this backup's recovery inventory.") }
        let appID = String(number(undo, "appId"))
        let allowed = [disk.storage.appendingPathComponent(accountID).appendingPathComponent(appID), disk.steam.appendingPathComponent("userdata").appendingPathComponent(accountID).appendingPathComponent(appID)]
        guard !operations.isEmpty, allowed.allSatisfy({ !isLink($0) && !isLink($0.deletingLastPathComponent()) }) else {
            throw AppError.message("No safe recovery location is available.")
        }
        var restored = 0, skipped = 0
        for operation in operations {
            let file = URL(fileURLWithPath: string(operation, "dest")), target = URL(fileURLWithPath: string(operation, "source"))
            guard string(operation, "type") == "file_copy", disk.contains(backup, file), !isLink(file), !isLink(target), allowed.contains(where: { disk.contains($0, target) }) else { skipped += 1; continue }
            do {
                let data = try Data(contentsOf: file)
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try data.write(to: target, options: .atomic); restored += 1
            } catch { skipped += 1 }
        }
        return "Restored \(restored) file(s), \(skipped) skipped."
    }
    func deleteBackup(_ path: String) throws { try FileManager.default.removeItem(at: validBackup(path)) }
    // The inventory is published last, after every file was copied successfully.
    @discardableResult func create(_ app: Int, allowEmpty: Bool = false) throws -> [URL] {
        guard (1...0xffffff).contains(app), !accountID.isEmpty, UInt32(accountID) != nil else {
            throw AppError.message("Invalid game or Steam account.")
        }
        let parents = [disk.storage, disk.steam.appendingPathComponent("userdata")]
        let sources = parents.map { $0.appendingPathComponent(accountID).appendingPathComponent(String(app)) }
        let backup = backupRoot.appendingPathComponent("\(app)_\(UUID().uuidString)")
        guard disk.contains(disk.root, backupRoot), !isLink(backupRoot), !isLink(backupRoot.deletingLastPathComponent()) else {
            throw AppError.message("Invalid backup folder.")
        }
        var operations: [[String: Any]] = []
        do {
            for (index, source) in sources.enumerated() {
                guard !isLink(source), !isLink(source.deletingLastPathComponent()), disk.contains(parents[index], source) else {
                    throw AppError.message("Unexpected save location. No files were removed.")
                }
                guard disk.files.fileExists(atPath: source.path) else { continue }
                var scanError: Error?
                guard let scan = disk.files.enumerator(at: source, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                          errorHandler: { _, error in scanError = error; return false }) else {
                    throw AppError.message("Could not read the save folder.")
                }
                for case let file as URL in scan {
                    let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                    guard info.isSymbolicLink != true, disk.contains(source, file) else {
                        throw AppError.message("Unexpected save path. No files were removed.")
                    }
                    guard info.isRegularFile == true else { continue }
                    let relative = String(file.path.dropFirst(source.path.count + 1))
                    let target = backup.appendingPathComponent(index == 0 ? "storage" : "userdata").appendingPathComponent(relative)
                    try disk.files.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try disk.files.copyItem(at: file, to: target)
                    operations.append(["type": "file_copy", "source": file.path, "dest": target.path, "appId": app])
                }
                if let scanError { throw scanError }
            }
            guard !operations.isEmpty else {
                if allowEmpty { return [] }
                throw AppError.message("No local files were found for this game.")
            }
            try disk.write(["version": 1, "timestamp": ISO8601DateFormatter().string(from: Date()), "appId": app,
                            "accountId": accountID, "operations": operations], to: backup.appendingPathComponent("undo_log.json"))
            return sources
        } catch {
            try? disk.files.removeItem(at: backup)
            throw error
        }
    }
}

@MainActor public extension BackendStore {
    func readBackups() async {
        let archive = native.archive
        let rows = await Task.detached(priority: .utility) { archive.listBackups() }.value
        guard native.account.id == archive.accountID else { return }
        backups = rows.sorted { string($0, "timestamp") > string($1, "timestamp") }
        for row in rows {
            let id = number(row, "appId")
            backupNames[id] = native.gameName(id)
        }
    }

    func createBackup(_ id: Int) async throws {
        let archive = native.archive
        _ = try await Task.detached(priority: .utility) { try archive.create(id) }.value
        await readBackups()
    }

    func restore(_ path: String) async throws -> String {
        try native.checkContext()
        let archive = native.archive
        let message = try await Task.detached(priority: .utility) { try archive.restoreBackup(path) }.value
        await native.readLibrary()
        return message
    }

    func removeBackup(_ path: String) async throws {
        try native.checkContext()
        let archive = native.archive
        try await Task.detached(priority: .utility) { try archive.deleteBackup(path) }.value
        await readBackups()
    }

    func removeGameData(_ appID: Int) async throws { try await native.deleteAppData(appID) }
    func scanUnreferencedFiles() async -> [[String: Any]] {
        await Task.detached(priority: .utility) { [disk = native.disk, id = native.account.id, cache = native.cache] in
            disk.unreferencedFiles(account: id, cache: cache)
        }.value
    }
}
