import Foundation
import Security
import CloudRedirectSupport

public struct CloudSettingsChanged: LocalizedError, Sendable {
    public var errorDescription: String? { "The Steam account or cloud settings changed. Refresh and try again." }
}

// This interface is shared with native hosts. Loading the preferences page does
// not enumerate saves, launch a credential helper, or contact a provider.
@MainActor public extension BackendStore {
    var saveDirectory: URL { native.disk.storage.appendingPathComponent(native.account.id) }
    var backupDirectory: URL { native.backupRoot }
    var scriptDirectory: URL { native.disk.steam.appendingPathComponent("config/stplug-in") }
    var currentProvider: String { native.provider }
    var selectedAppIDs: String {
        (native.config["apps"] as? [Int] ?? []).map(String.init).joined(separator: ", ")
    }
    var isRedirecting: Bool { native.config["enabled"] as? Bool ?? false }
    var pins: [String: Any] { native.manifestSettings() }

    func loadPreferences(checkRuntime: Bool = true) async throws {
        try native.readPreferences()
        if checkRuntime { await native.checkDeployment() }
    }

    func updateSetting(_ key: String, value: Any) async throws {
        try await native.set(key, value: value)
    }

    func setRedirect(_ enabled: Bool, appIDs: String) async throws {
        _ = try await native.invoke("saveManagedIDs", args: [appIDs, enabled], target: "backend")
    }

    func chooseFolder(_ url: URL) async throws {
        let path = url.standardizedFileURL.path
        let ready = await Task.detached { () -> Bool in
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory)
                && isDirectory.boolValue && FileManager.default.isWritableFile(atPath: path)
        }.value
        guard ready else { throw AppError.message("Select a writable folder.") }
        // Change path and provider together so cancelling the picker leaves the old provider intact.
        native.config["sync_path"] = path
        native.config["sync_folder_path"] = path
        try await native.set("providerName", value: "folder")
    }

    func loadGames() async throws {
        try native.readPreferences()
        native.remoteIDs = []
        cloudFiles = []
        cloudGames = []
        await native.readLibrary()
        try Task.checkCancellation()
        try await native.refreshStatus()
        try await native.fetchRemote()
    }

    func loadCredentials() async throws -> [String: Any] {
        switch currentProvider {
        case "r2", "s3":
            let method = currentProvider == "r2" ? "getR2Credentials" : "getS3Credentials"
            return try await native.invoke(method, args: [], target: "backend") as? [String: Any] ?? [:]
        default:
            try await native.refreshStatus()
            return [:]
        }
    }

    func saveCredentials(_ fields: [Any]) async throws {
        try native.checkContext()
        guard ["r2", "s3"].contains(currentProvider) else { throw AppError.message("Choose object storage first.") }
        _ = try await native.saveCredentials(currentProvider, args: fields)
    }

    func connect() async throws {
        try native.checkContext()
        let name = currentProvider
        _ = try await native.invoke("startAuth", args: [name, native.tokenPath(name)], target: "oauth")
    }

    func disconnect() async throws {
        try native.checkContext()
        guard ["gdrive", "onedrive"].contains(currentProvider) else { throw AppError.message("Choose a connected account first.") }
        let path = native.tokenPath(currentProvider)
        let result = await Task.detached { ProviderCredentials.disconnect(path: path) }.value
        guard result == errSecSuccess else {
            throw AppError.message(result == errSecUnimplemented
                ? "Update the CloudRedirect runtime before disconnecting."
                : "Could not disconnect this account. Check Keychain permissions.")
        }
        native.remoteIDs = []
        native.authenticated = false
        cloudFiles = []
        cloudGames = []
        native.rebuildGames()
    }

    func checkConnection() async throws {
        if currentProvider == "local" || currentProvider == "folder" {
            try await native.refreshStatus()
            guard native.authenticated else { throw AppError.message("The save folder is unavailable.") }
            return
        }
        _ = try await native.invoke("testProviderConnection", args: [currentProvider], target: "backend")
    }

    func runtimeAction(_ method: String, confirmed: Bool = false) async throws -> String? {
        guard ["deploy", "update", "undeploy"].contains(method) else {
            throw AppError.message("Unknown runtime action.")
        }
        let result = try await native.invoke(method, args: [confirmed], target: "deployer")
        if let warning = result as? [String: Any], warning["confirmationRequired"] as? Bool == true {
            return string(warning, "message")
        }
        return nil
    }

    func refreshFiles(appID: Int, removing: [String] = []) async throws {
        guard !cloudBusy else { throw AppError.message("Wait for the previous request to finish.") }
        let community = appID == 760
        if !removing.isEmpty {
            try native.checkContext()
            let names = Set(cloudFiles.map { string($0, "name") })
            guard cloudAppID == appID, cloudCommunity == community,
                  removing.allSatisfy({ !$0.isEmpty && names.contains($0) }) else {
                throw AppError.message("Refresh the list before deleting files.")
            }
        }
        cloudAppID = appID
        cloudCommunity = community
        cloudFiles = []
        let method = (community ? "steamCloud" : "cloudSave") + (removing.isEmpty ? "List" : "Delete")
        try await native.cloudFiles(method, args: [appID, removing])
    }

    func refreshPins() async {
        let rows = await Task.detached(priority: .utility) { [disk = native.disk, cache = native.cache] in
            disk.scriptInventory(cache: cache)
        }.value
        await native.resolveNames(Set(rows.map { number($0, "appId") }))
        manifestSettings = native.manifestSettings()
        manifestGames = rows.map {
            var row = $0
            row["name"] = native.gameName(number(row, "appId"))
            return row
        }
    }

    func savePins(enabled: Bool, comment: Bool, ids: [Int]) async throws {
        _ = try await native.invoke("saveManifestSettings", args: [enabled, comment, ids], target: "backend")
        manifestSettings = native.manifestSettings()
    }

    func scan(_ source: String) async throws { try await native.scanProvider(source) }
    func cancelMigration() { native.migrationCommand?.cancel() }
    func migrate(from source: String, to destination: String) async throws {
        _ = try await native.invoke("startMigration", args: [source, destination], target: "backend")
    }
}
