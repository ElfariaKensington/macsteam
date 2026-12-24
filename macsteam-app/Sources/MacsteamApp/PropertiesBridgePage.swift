// CDP bridge for the achievements tab in Steam's game-properties window.
import AppKit
import Darwin
import Foundation

struct PropertiesAchievementRequest: Decodable {
    let req: String
    let action: String
    let title: String?
    let appid: Int?
    let ids: [String]?
    let upload: Bool?
}

@MainActor
final class PropertiesBridgePage {
    private let socket: URLSessionWebSocketTask
    private let handler = PropertiesAchievementHandler()
    private var nextID = 0
    private var waiting: [Int: CheckedContinuation<Data, Error>] = [:]
    private var reader: Task<Void, Never>?
    private(set) var closed = false

    init(socket: URLSessionWebSocketTask) {
        self.socket = socket
    }

    func start() {
        socket.resume()
        reader = Task { [weak self] in
            guard let self else { return }
            do {
                while !Task.isCancelled {
                    let message = try await socket.receive()
                    let data: Data
                    switch message {
                    case .string(let text): data = Data(text.utf8)
                    case .data(let bytes): data = bytes
                    @unknown default: continue
                    }
                    guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                        continue
                    }
                    received(object)
                }
            } catch {
                close()
            }
        }
        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await call("Page.enable")
                _ = try await call("Runtime.enable")
                _ = try await call("Runtime.addBinding", ["name": "macsteamAchievements"])
                guard let file = Self.bundledScript() else { throw URLError(.fileDoesNotExist) }
                let source = try String(contentsOf: file, encoding: .utf8)
                let reset = """
                try {
                  if (typeof window.__macsteamPropertiesTeardown === 'function') {
                    window.__macsteamPropertiesTeardown();
                  }
                } catch (e) {}
                try {
                  document.getElementById('macsteam-properties-layer')?.remove();
                  document.getElementById('macsteam-properties-picker')?.remove();
                  document.querySelectorAll('#macsteam-properties-pane').forEach(function (el) { el.remove(); });
                  document.querySelectorAll('[data-macsteam-dimmed]').forEach(function (el) { el.removeAttribute('data-macsteam-dimmed'); });
                  delete window.__macsteamPropertiesInstalled;
                } catch (e) {}
                """
                _ = try await call("Runtime.evaluate", ["expression": reset])
                _ = try await call("Page.addScriptToEvaluateOnNewDocument", ["source": source])
                let result = try await call("Runtime.evaluate", ["expression": source])
                if result["exceptionDetails"] != nil {
                    throw URLError(.badServerResponse)
                }
            } catch {
                NSLog("macSteam properties tab could not attach: %@", error.localizedDescription)
                close()
            }
        }
    }

    private static func bundledScript() -> URL? {
        if let bundleDir = Bundle.main.resourceURL?.appendingPathComponent("MacsteamApp_MacsteamApp.bundle"),
           let bundle = Bundle(url: bundleDir),
           let url = bundle.url(forResource: "properties", withExtension: "js") {
            return url
        }
        let bundled = Bundle.main.resourceURL?
            .appendingPathComponent("MacsteamApp_MacsteamApp.bundle/properties.js")
        if let bundled, FileManager.default.fileExists(atPath: bundled.path) { return bundled }
        if let file = Bundle.main.url(forResource: "properties", withExtension: "js") { return file }
        #if SWIFT_PACKAGE
        return Bundle.module.url(forResource: "properties", withExtension: "js")
        #else
        return nil
        #endif
    }

    func close() {
        guard !closed else { return }
        closed = true
        socket.cancel(with: .goingAway, reason: nil)
        reader?.cancel()
        let pending = waiting
        waiting.removeAll()
        pending.values.forEach { $0.resume(throwing: URLError(.networkConnectionLost)) }
    }

    private func call(_ method: String, _ parameters: [String: Any] = [:]) async throws -> [String: Any] {
        guard !closed else { throw URLError(.networkConnectionLost) }
        nextID += 1
        let id = nextID
        let data = try JSONSerialization.data(withJSONObject: ["id": id, "method": method, "params": parameters])
        let text = String(decoding: data, as: UTF8.self)
        let reply: Data = try await withCheckedThrowingContinuation { continuation in
            waiting[id] = continuation
            Task {
                do { try await socket.send(.string(text)) }
                catch { waiting.removeValue(forKey: id)?.resume(throwing: error) }
            }
            Task {
                try? await Task.sleep(for: .seconds(8))
                waiting.removeValue(forKey: id)?.resume(throwing: URLError(.timedOut))
            }
        }
        return try JSONSerialization.jsonObject(with: reply) as? [String: Any] ?? [:]
    }

    private func received(_ message: [String: Any]) {
        if let id = message["id"] as? Int {
            if let error = message["error"] as? [String: Any] {
                waiting.removeValue(forKey: id)?.resume(throwing: URLError(
                    .cannotParseResponse,
                    userInfo: [NSLocalizedDescriptionKey: error["message"] as? String ?? "Steam rejected the request."]))
            } else {
                let data = (try? JSONSerialization.data(withJSONObject: message["result"] as? [String: Any] ?? [:]))
                    ?? Data("{}".utf8)
                waiting.removeValue(forKey: id)?.resume(returning: data)
            }
            return
        }

        let params = message["params"] as? [String: Any] ?? [:]
        guard message["method"] as? String == "Runtime.bindingCalled",
              params["name"] as? String == "macsteamAchievements",
              let payload = params["payload"] as? String,
              payload.utf8.count <= 512 * 1024,
              let data = payload.data(using: .utf8),
              let request = try? JSONDecoder().decode(PropertiesAchievementRequest.self, from: data),
              request.req.count <= 80,
              (request.ids?.count ?? 0) <= 2000,
              (request.ids ?? []).allSatisfy({ $0.count <= 120 }),
              (request.title?.count ?? 0) <= 120 else { return }

        Task { await respond(to: request) }
    }

    private func respond(to request: PropertiesAchievementRequest) async {
        let result = await handler.handle(request)
        let payload: [Any] = [
            request.req, result.ok, result.message, result.data ?? NSNull()
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let arguments = String(data: data, encoding: .utf8) else { return }
        _ = try? await call("Runtime.evaluate", [
            "expression": "window.macsteamAchievementResult(...\(arguments))"
        ])
    }

}

@MainActor
final class PropertiesAchievementHandler {
    private let store = ConfigStore()
    private let schemaFetcher = AchievementSchemaFetcher()

    struct Result {
        let ok: Bool
        let message: String
        let data: [String: Any]?
    }

    func handle(_ request: PropertiesAchievementRequest) async -> Result {
        switch request.action {
        case "list":
            guard let title = request.title, !title.isEmpty else {
                return Result(ok: false, message: "Could not read the game name.", data: nil)
            }
            guard let appID = resolveAppID(title) else {
                return Result(ok: false, message: "Could not match this game to a Steam AppID.", data: nil)
            }
            store.load()
            var definitions: [AchievementDefinition]
            do {
                definitions = try AchievementCatalog.load(appID: appID)
            } catch {
                if await schemaFetcher.storeHasAchievements(appID: appID) == false {
                    return Result(ok: false,
                                  message: "This game does not have Steam achievements.",
                                  data: nil)
                }
                if await schemaFetcher.ensureSchema(appID: appID),
                   let loaded = try? AchievementCatalog.load(appID: appID) {
                    definitions = loaded
                } else {
                    return Result(ok: false, message: error.localizedDescription, data: nil)
                }
            }

            let selection = store.config.achievementSelection(for: appID)
            let selected: Set<String>
            if selection?.all == true {
                selected = Set(definitions.map(\.id))
            } else {
                selected = Set(selection?.ids ?? [])
            }
            let earned = AchievementCatalog.earnedIDs(appID: appID, definitions: definitions)
            let rows: [[String: Any]] = definitions.map { definition in
                [
                    "id": definition.id,
                    "name": definition.name,
                    "description": definition.detail,
                    "hidden": definition.hidden,
                    "selected": earned.contains(definition.id) || selected.contains(definition.id),
                    "earned": earned.contains(definition.id),
                ]
            }
            return Result(ok: true, message: "", data: ["appid": appID, "achievements": rows])

        case "upload":
            guard let title = request.title, !title.isEmpty,
                  let appID = resolveAppID(title) else {
                return Result(ok: false, message: "Could not match this game to a Steam AppID.", data: nil)
            }
            store.load()
            var definitions: [AchievementDefinition]
            do {
                definitions = try AchievementCatalog.load(appID: appID)
            } catch {
                if await schemaFetcher.storeHasAchievements(appID: appID) == false {
                    return Result(ok: false,
                                  message: "This game does not have Steam achievements.",
                                  data: nil)
                }
                if await schemaFetcher.ensureSchema(appID: appID),
                   let loaded = try? AchievementCatalog.load(appID: appID) {
                    definitions = loaded
                } else {
                    return Result(ok: false, message: error.localizedDescription, data: nil)
                }
            }
            let selection = store.config.achievementSelection(for: appID)
            let ids: [String]
            if selection?.all == true {
                ids = definitions.map(\.id)
            } else {
                ids = selection?.ids ?? []
            }
            guard !ids.isEmpty else {
                return Result(ok: false,
                              message: "No achievements are selected. Use Manage Achievements first.",
                              data: nil)
            }
            let upload = await SteamAchievementUploader.upload(
                appID: appID, ids: ids, allIDs: definitions.map(\.id))
            return Result(ok: upload.ok, message: upload.message, data: nil)

        case "clear":
            guard let title = request.title, !title.isEmpty,
                  let appID = resolveAppID(title) else {
                return Result(ok: false, message: "Could not match this game to a Steam AppID.", data: nil)
            }
            store.load()
            do {
                try store.setAchievementAll(appID, enabled: false)
                CFNotificationCenterPostNotification(
                    CFNotificationCenterGetDarwinNotifyCenter(),
                    CFNotificationName(rawValue: "com.macsteam.achievements.refresh" as CFString),
                    nil, nil, true)
                return Result(ok: true,
                              message: "Selection cleared and applied.",
                              data: nil)
            } catch {
                return Result(ok: false, message: error.localizedDescription, data: nil)
            }

        case "save":
            guard let appID = request.appid, appID > 0, appID <= 0xffffff else {
                return Result(ok: false, message: "Invalid AppID.", data: nil)
            }
            guard let ids = request.ids else {
                return Result(ok: false, message: "No achievement selection was sent.", data: nil)
            }
            store.load()
            let definitions = (try? AchievementCatalog.load(appID: appID)) ?? []
            let known = Set(definitions.map(\.id))
            let chosen = definitions.isEmpty
                ? Array(Set(ids)).sorted()
                : Array(Set(ids).intersection(known)).sorted()

            do {
                let earned = AchievementCatalog.earnedIDs(appID: appID, definitions: definitions)
                let current = store.config.achievementSelection(for: appID)
                let configuredIDs = Set(current?.ids ?? [])
                let chosenSet = Set(chosen)
                AchievementSpoofState.clearLocked(appID: appID, ids: chosenSet)
                let removedEarned = earned.subtracting(chosenSet)
                let clearedLocal = removedEarned.isEmpty
                    ? 0
                    : try AchievementCatalog.clearLocalUnlocks(
                        appID: appID, ids: removedEarned, definitions: definitions)
                if clearedLocal > 0 {
                    AchievementSpoofState.recordLocked(appID: appID, ids: removedEarned)
                }
                let manual = chosen.filter {
                    !earned.contains($0) || current?.all == true || configuredIDs.contains($0)
                }
                if manual.isEmpty {
                    try store.setAchievementAll(appID, enabled: false)
                } else if manual.count == definitions.count && !definitions.isEmpty {
                    try store.setAchievementAll(appID, enabled: true)
                } else {
                    try store.setAchievementIDs(appID, ids: manual)
                }
                CFNotificationCenterPostNotification(
                    CFNotificationCenterGetDarwinNotifyCenter(),
                    CFNotificationName(rawValue: "com.macsteam.achievements.refresh" as CFString),
                    nil, nil, true)

                var message: String
                if !manual.isEmpty && clearedLocal > 0 {
                    message = "Updated achievements (\(manual.count) unlocked, \(clearedLocal) locked)."
                } else if clearedLocal > 0 {
                    message = "Locked \(clearedLocal) achievement\(clearedLocal == 1 ? "" : "s") locally."
                } else if manual.isEmpty {
                    message = "No achievement changes to apply."
                } else {
                    message = "Applied \(manual.count) manual achievement unlock\(manual.count == 1 ? "" : "s")."
                }

                if request.upload == true {
                    let upload = await SteamAchievementUploader.upload(
                        appID: appID, ids: chosen, allIDs: definitions.map(\.id))
                    message = upload.message
                    return Result(ok: upload.ok, message: message, data: nil)
                }
                return Result(ok: true, message: message, data: nil)
            } catch {
                return Result(ok: false, message: error.localizedDescription, data: nil)
            }

        default:
            return Result(ok: false, message: "Unknown achievement action.", data: nil)
        }
    }

    private func resolveAppID(_ title: String) -> Int? {
        store.load()
        if let match = store.config.appNames.first(where: {
            $0.value.caseInsensitiveCompare(title) == .orderedSame
        }) {
            return match.key
        }
        return SteamLibrary.appID(named: title)
    }
}

@MainActor
final class SharedContextAchievementBridge {
    private var targetID: String?
    private var lastConfigStamp: Date?
    private var lastPayload: String?

    func sync(targetID: String, endpoint: URL, session: URLSession) async {
        let cfg = (try? String(contentsOf: Paths.configFile, encoding: .utf8))
            .map(MacsteamConfig.parse) ?? MacsteamConfig()
        let spoof = Self.loadSpoofMap(from: cfg)
        // Achievements macSteam unlocked that the current selection no longer
        // includes. Steam may still have the old values in memory, so keep them
        // hidden until the next Steam start verifies the restored stats cache.
        let hidden = AchievementSpoofState.suppressedAchievements(
            selections: cfg.achievementSpoof)
        guard let spoofData = try? JSONSerialization.data(withJSONObject: spoof),
              let spoofJSON = String(data: spoofData, encoding: .utf8),
              let hiddenData = try? JSONSerialization.data(withJSONObject: hidden),
              let hiddenJSON = String(data: hiddenData, encoding: .utf8),
              let signatureData = try? JSONSerialization.data(
                  withJSONObject: ["spoof": spoof, "hidden": hidden]),
              let signature = String(data: signatureData, encoding: .utf8) else { return }
        if self.targetID == targetID && self.lastPayload == signature {
            return
        }

        let expression = """
        (() => {
          window.__macsteamAchSpoof = \(spoofJSON);
          window.__macsteamAchHidden = \(hiddenJSON);
          window.__macsteamAchCache = {};
          const refreshDetails = (appid) => {
            const key = String(appid);
            const hasSpoof = window.__macsteamAchSpoof && window.__macsteamAchSpoof[key];
            const hasHidden = window.__macsteamAchHidden && window.__macsteamAchHidden[key];
            if (!hasSpoof && !hasHidden) return;
            if (window.__macsteamAchPending && window.__macsteamAchPending[key]) return;
            window.__macsteamAchPending = window.__macsteamAchPending || {};
            window.__macsteamAchPending[key] = true;
            SteamClient.Apps.GetMyAchievementsForApp(Number(appid)).then((res) => {
              delete window.__macsteamAchPending[key];
              const list = res && res.data && Array.isArray(res.data.rgAchievements) ? res.data.rgAchievements : null;
              if (!list) return;
              const achieved = list.filter(a => a.bAchieved);
              const unachieved = list.filter(a => !a.bAchieved);
              window.__macsteamAchCache[key] = {
                vecHighlight: achieved.slice(0, 12),
                vecUnachieved: unachieved,
                vecAchievedHidden: achieved.filter(a => a.bHidden),
                nTotal: list.length,
                nAchieved: achieved.length
              };
              if (typeof appDetailsStore !== "undefined" && typeof appDetailsStore.AppDetailsChanged === "function") {
                try { appDetailsStore.AppDetailsChanged(Number(appid)); } catch {}
              }
            }).catch(() => { delete window.__macsteamAchPending[key]; });
          };
          if (!window.__macsteamAchPatched) {
            if (typeof SteamClient === "undefined" || !SteamClient.Apps || typeof SteamClient.Apps.GetMyAchievementsForApp !== "function") return "pending";
            window.__macsteamAchPatched = true;
            const orig = SteamClient.Apps.GetMyAchievementsForApp.bind(SteamClient.Apps);
            SteamClient.Apps.GetMyAchievementsForApp = async function(appid) {
              const res = await orig(appid);
              const key = String(appid);
              const spoof = (window.__macsteamAchSpoof || {})[key];
              const hidden = (window.__macsteamAchHidden || {})[key];
              if ((!spoof && !hidden) || !res || !res.data || !Array.isArray(res.data.rgAchievements)) return res;
              const all = spoof === "all";
              const set = all ? null : (Array.isArray(spoof) ? new Set(spoof) : null);
              const now = Math.floor(Date.now() / 1000);
              if (spoof) {
                for (const a of res.data.rgAchievements) {
                  if (all || (set && set.has(a.strID))) {
                    a.bAchieved = true;
                    if (!a.rtUnlocked) a.rtUnlocked = now;
                  }
                }
              }
              if (Array.isArray(hidden) && hidden.length) {
                const hiddenSet = new Set(hidden);
                for (const a of res.data.rgAchievements) {
                  if (hiddenSet.has(a.strID)) {
                    a.bAchieved = false;
                    a.rtUnlocked = 0;
                  }
                }
              }
              return res;
            };
          }
          if (!window.__macsteamAchDetailsPatched && typeof appDetailsStore !== "undefined" && typeof appDetailsStore.GetAchievements === "function") {
            window.__macsteamAchDetailsPatched = true;
            const origGetAch = appDetailsStore.GetAchievements.bind(appDetailsStore);
            appDetailsStore.GetAchievements = function(appid) {
              const res = origGetAch(appid);
              const key = String(appid);
              const spoof = (window.__macsteamAchSpoof || {})[key];
              const hidden = (window.__macsteamAchHidden || {})[key];
              if (!spoof && !hidden) return res;
              const cached = window.__macsteamAchCache && window.__macsteamAchCache[key];
              if (cached) return cached;
              refreshDetails(appid);
              return res;
            };
          }
          if (!window.__macsteamAchProgPatched && typeof appAchievementProgressCache !== "undefined" && typeof appAchievementProgressCache.GetAchievementProgress === "function") {
            window.__macsteamAchProgPatched = true;
            const origProg = appAchievementProgressCache.GetAchievementProgress.bind(appAchievementProgressCache);
            appAchievementProgressCache.GetAchievementProgress = function(appid) {
              const key = String(appid);
              const spoof = (window.__macsteamAchSpoof || {})[key];
              const hidden = (window.__macsteamAchHidden || {})[key];
              if (!spoof && !hidden) return origProg(appid);
              if (spoof === "all" && !hidden) return 100;
              const cached = window.__macsteamAchCache && window.__macsteamAchCache[key];
              if (cached && cached.nTotal > 0) return Math.round((cached.nAchieved / cached.nTotal) * 100);
              refreshDetails(appid);
              return origProg(appid);
            };
          }
          const ids = new Set([
            ...Object.keys(window.__macsteamAchSpoof || {}),
            ...Object.keys(window.__macsteamAchHidden || {}),
          ]);
          for (const appid of ids) refreshDetails(appid);
          return (window.__macsteamAchDetailsPatched && window.__macsteamAchProgPatched) ? "installed" : "updated";
        })()
        """

        if await Self.evaluateStatus(expression: expression, endpoint: endpoint, session: session) == "installed" {
            self.targetID = targetID
            self.lastPayload = signature
        }
    }

    static func loadSpoofMap(from cfg: MacsteamConfig) -> [String: Any] {
        var map: [String: Any] = [:]
        for (appID, sel) in cfg.achievementSpoof {
            if sel.all {
                map[String(appID)] = "all"
            } else if !sel.ids.isEmpty {
                map[String(appID)] = sel.ids
            }
        }
        return map
    }

    static func evaluateStatus(expression: String, endpoint: URL, session: URLSession) async -> String? {
        let socket = session.webSocketTask(with: endpoint)
        socket.resume()
        defer { socket.cancel(with: .normalClosure, reason: nil) }

        let command: [String: Any] = [
            "id": 1,
            "method": "Runtime.evaluate",
            "params": ["expression": expression, "returnByValue": true],
        ]
        guard let encoded = try? JSONSerialization.data(withJSONObject: command) else { return nil }
        do {
            try await socket.send(.string(String(decoding: encoded, as: UTF8.self)))
            for _ in 0..<8 {
                let message = try await socket.receive()
                let reply: Data
                switch message {
                case .string(let text): reply = Data(text.utf8)
                case .data(let bytes): reply = bytes
                @unknown default: continue
                }
                guard let object = try? JSONSerialization.jsonObject(with: reply) as? [String: Any],
                      object["id"] as? Int == 1,
                      let outer = object["result"] as? [String: Any],
                      let remote = outer["result"] as? [String: Any],
                      let status = remote["value"] as? String else { continue }
                return status
            }
        } catch {
            // Will retry on the next poll tick if the target is still starting.
        }
        return nil
    }
}

@MainActor
final class SteamQueryCacheAchievementBridge {
    private struct FileStamp: Equatable {
        let inode: ino_t
        let seconds: Int
        let nanoseconds: Int
        let size: off_t

        init?(_ url: URL) {
            var info = stat()
            guard lstat(url.path, &info) == 0 else { return nil }
            inode = info.st_ino
            seconds = info.st_mtimespec.tv_sec
            nanoseconds = info.st_mtimespec.tv_nsec
            size = info.st_size
        }
    }

    private struct CachedStatsFile {
        let stats: FileStamp
        let schema: FileStamp
        let earned: [String: Int]
    }

    private var targetID: String?
    private var lastPayload: String?
    private var fileCache: [String: CachedStatsFile] = [:]

    func loadEarnedMap(in statsDir: URL) -> [String: [String: [String: Int]]] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: statsDir.path) else {
            return [:]
        }
        var result: [String: [String: [String: Int]]] = [:]
        for name in names where name.hasPrefix("UserGameStats_") && name.hasSuffix(".bin") && !name.hasPrefix("UserGameStatsSchema_") {
            let stem = String(name.dropFirst("UserGameStats_".count).dropLast(".bin".count))
            let parts = stem.split(separator: "_")
            guard parts.count == 2, let accountID = UInt64(parts[0]), let appID = Int(parts[1]), appID > 0 else { continue }

            let url = statsDir.appendingPathComponent(name)
            // Steam may write stats first and download or replace the schema later.
            // A failed read during either write must never freeze an empty result.
            let schemaURL = statsDir.appendingPathComponent("UserGameStatsSchema_\(appID).bin")
            guard let stats = FileStamp(url), let schema = FileStamp(schemaURL) else { continue }
            let earned: [String: Int]
            if let cached = fileCache[name], cached.stats == stats, cached.schema == schema {
                earned = cached.earned
            } else {
                guard let parsed = Self.parseStatsFile(url: url, schemaURL: schemaURL) else { continue }
                earned = parsed
                fileCache[name] = CachedStatsFile(stats: stats, schema: schema, earned: earned)
            }
            if !earned.isEmpty {
                let acctKey = String(accountID)
                var byApp = result[acctKey] ?? [:]
                byApp[String(appID)] = earned
                result[acctKey] = byApp
            }
        }
        return result
    }

    private static func parseStatsFile(url: URL, schemaURL: URL) -> [String: Int]? {
        guard let schema = try? BKV.parse(Data(contentsOf: schemaURL)) else {
            return nil
        }
        return AchievementCatalog.cachedUnlockTimes(at: url, definitions: AchievementCatalog.parse(schema))
    }

    func sync(targetID: String, endpoint: URL, session: URLSession) async {
        let cfg = (try? String(contentsOf: Paths.configFile, encoding: .utf8)).map(MacsteamConfig.parse) ?? MacsteamConfig()
        var spoofMap: [String: Any] = [:]
        for (appID, sel) in cfg.achievementSpoof {
            if sel.all {
                spoofMap[String(appID)] = "all"
            } else if !sel.ids.isEmpty {
                spoofMap[String(appID)] = sel.ids
            }
        }
        let configuredApps = Set(cfg.apps).union(cfg.achievementSpoof.keys).sorted().map(String.init)
        let hidden = AchievementSpoofState.suppressedAchievements(
            selections: cfg.achievementSpoof)
        let earnedByAcct = loadEarnedMap(in: Paths.steamRoot.appendingPathComponent("appcache/stats"))
        let payloadObj: [String: Any] = [
            "configured": configuredApps,
            "spoof": spoofMap,
            "hidden": hidden,
            "earned": earnedByAcct,
        ]
        guard let jsonData = try? JSONSerialization.data(withJSONObject: payloadObj, options: [.sortedKeys]),
              let json = String(data: jsonData, encoding: .utf8) else { return }
        if self.targetID == targetID && self.lastPayload == json {
            return
        }

        let expression = Self.refreshExpression(json: json)
        if await SharedContextAchievementBridge.evaluateStatus(expression: expression, endpoint: endpoint, session: session) == "installed" {
            self.targetID = targetID
            self.lastPayload = json
        }
    }

    static func refreshExpression(json: String) -> String {
        """
        (() => {
          const payload = \(json);
          window.__macsteamAchConfigured = payload.configured || [];
          window.__macsteamAchSpoofMap = payload.spoof || {};
          window.__macsteamAchHiddenMap = payload.hidden || {};
          const previousEarned = window.__macsteamAchEarnedByAcct || {};
          const earned = payload.earned || {};
          window.__macsteamAchAdded = window.__macsteamAchAdded || {};
          const findQC = () => {
            if (window.__macsteamQC && typeof window.__macsteamQC.getQueryCache === "function") return window.__macsteamQC;
            const el = Array.from(document.querySelectorAll("*")).find(e => Object.keys(e).some(k => k.startsWith("__reactFiber") || k.startsWith("__reactContainer")));
            if (!el) return null;
            const fk = Object.keys(el).find(k => k.startsWith("__reactFiber") || k.startsWith("__reactContainer"));
            let cur = el[fk];
            while (cur && cur.return) cur = cur.return;
            const q = cur ? [cur] : [];
            const seen = new Set();
            while (q.length) {
              const n = q.shift();
              if (!n || seen.has(n)) continue;
              seen.add(n);
              if (n.memoizedProps && n.memoizedProps.client && typeof n.memoizedProps.client.getQueryCache === "function") {
                window.__macsteamQC = n.memoizedProps.client;
                return window.__macsteamQC;
              }
              if (n.child) q.push(n.child);
              if (n.sibling) q.push(n.sibling);
            }
            return null;
          };
          const qc = findQC();
          if (!qc) return "pending";
          window.__macsteamAchEarnedByAcct = earned;

          // Current Steam merges local progress with its server response.
          // Refresh the matching account's native local query when the game
          // writes new progress. Steam owns the result and all notifications.
          const queries = qc.getQueryCache().getAll();
          for (const q of queries) {
            const key = q.queryKey;
            if (!Array.isArray(key) || key[0] !== "achievements" || key[2] !== "local_user_achievements") continue;
            const app = String(key[1]);
            let account;
            try { account = (BigInt(key[3]) - 76561197960265728n).toString(); } catch { continue; }
            const before = previousEarned[account]?.[app];
            const current = earned[account]?.[app];
            if (JSON.stringify(before) === JSON.stringify(current)) continue;
            qc.invalidateQueries?.({queryKey: key, exact: true});
          }

          const applyForApp = (appid) => {
            if (window.__macsteamQApplying) return;
            const numId = Number(appid);
            const strId = String(appid);
            const allQ = qc.getQueryCache().getAll();
            const appQueries = allQ.filter(x => Array.isArray(x.queryKey) && x.queryKey[0] === "achievements" && Number(x.queryKey[1]) === numId);
            const schemaQ = appQueries.find(x => x.queryKey[2] === "schema_v2" && x.state?.data)
                || appQueries.find(x => x.queryKey[2] === "schema");
            const users = appQueries.filter(x => x.queryKey[2] === "user_achievements" && x.state?.data);
            const locals = appQueries.filter(x => x.queryKey[2] === "local_user_achievements" && x.state?.data);
            // Do not guess which profile to edit on a comparison page.
            if (users.length > 1 || locals.length > 1) return;
            const targets = [...users, ...locals];
            if (targets.length === 0) return;
            const schema = schemaQ && schemaQ.state && schemaQ.state.data;
            if (!schema) return;

            const configuredSet = new Set(window.__macsteamAchConfigured || []);
            const spoofEntry = (window.__macsteamAchSpoofMap || {})[strId];
            const hiddenEntry = (window.__macsteamAchHiddenMap || {})[strId];
            const hiddenSet = Array.isArray(hiddenEntry) ? new Set(hiddenEntry) : null;
            const spoofAll = spoofEntry === "all";
            const spoofSet = Array.isArray(spoofEntry) ? new Set(spoofEntry) : null;
            const isConfigured = configuredSet.has(strId);
            const now = Math.floor(Date.now() / 1000);

            for (const userQ of targets) {
              const user = userQ && userQ.state && userQ.state.data;
              if (!user) continue;
              let acctId = null;
              const steamIDStr = user.steamid || (typeof userQ.queryKey[3] === "string" ? userQ.queryKey[3] : null);
              if (steamIDStr) {
                try { acctId = (BigInt(steamIDStr) - 76561197960265728n).toString(); } catch {}
              }
              const acctEarned = acctId ? ((window.__macsteamAchEarnedByAcct || {})[acctId] || {})[strId] : null;
              const prevAcctEarned = acctId ? ((previousEarned || {})[acctId] || {})[strId] : null;
              const byAccount = window.__macsteamAchAdded[strId] || {};
              const added = byAccount[acctId || "unknown"] || {};
              if (!spoofEntry && !acctEarned && !prevAcctEarned && !isConfigured && !hiddenSet && Object.keys(added).length === 0) continue;

              const prevAch = user.achievements || {};
              const nextAch = { ...prevAch };
              let changed = false;

              const wantKeys = new Set();
              for (const g of schema.groups || []) {
                for (const a of g.achievements || []) {
                  const k = String(a.internal_key);
                  const earnedHit = acctEarned && Object.prototype.hasOwnProperty.call(acctEarned, a.api_name);
                  const earnedTime = earnedHit ? acctEarned[a.api_name] : 0;
                  // The cache writer reserves this timestamp for manual entries.
                  const gameDated = earnedTime > 0 && earnedTime !== \(AchievementCatalog.manualUnlockTimestamp);
                  const hiddenHit = hiddenSet && hiddenSet.has(a.api_name);
                  if (hiddenHit && !gameDated) {
                    // macSteam unlocked or locally locked this achievement and it is
                    // no longer selected. Steam may still cache it in memory.
                    if (nextAch[k]) {
                      delete nextAch[k];
                      changed = true;
                    }
                    continue;
                  }
                  const spoofHit = spoofAll || (spoofSet && spoofSet.has(a.api_name));
                  const wasEarnedLocally = Boolean(prevAcctEarned && Object.prototype.hasOwnProperty.call(prevAcctEarned, a.api_name));
                  if (!earnedHit && !spoofHit && wasEarnedLocally && nextAch[k]) {
                    delete nextAch[k];
                    delete added[k];
                    changed = true;
                    continue;
                  }
                  if (earnedHit || spoofHit) {
                    wantKeys.add(k);
                    if (!nextAch[k]?.unlocked || (gameDated && added[k] && nextAch[k].unlock_time !== earnedTime)) {
                      const t = earnedHit ? earnedTime : now;
                      nextAch[k] = { ...nextAch[k], internal_key: a.internal_key, unlocked: true, unlock_time: t };
                      if (!earnedHit || (spoofHit && !gameDated)) added[k] = true;
                      changed = true;
                    }
                    if (gameDated) delete added[k];
                  }
                }
              }
              for (const k of Object.keys(added)) {
                if (!wantKeys.has(k)) {
                  delete nextAch[k];
                  delete added[k];
                  changed = true;
                }
              }

              byAccount[acctId || "unknown"] = added;
              window.__macsteamAchAdded[strId] = byAccount;
              const prevGroups = user.groups || {};
              const nextGroups = { ...prevGroups };
              for (const g of schema.groups || []) {
                const gid = String(g.id);
                const achs = g.achievements || [];
                let completed = 0;
                for (const a of achs) {
                  const entry = nextAch[String(a.internal_key)];
                  if (entry && entry.unlocked) completed++;
                }
                const isComp = achs.length > 0 && completed >= achs.length;
                const prevG = prevGroups[gid] || { groupid: g.id };
                const wantAchievable = Boolean(prevG.is_achievable) || isConfigured || g.dlcappid === 0 || (g.dlcappid > 0 && configuredSet.has(String(g.dlcappid))) || completed > 0 || Boolean(spoofEntry);
                if (!prevGroups[gid] || prevG.is_achievable !== wantAchievable || prevG.completed_achievements !== completed || prevG.is_completed !== isComp) {
                  nextGroups[gid] = {
                    ...prevG,
                    groupid: g.id,
                    is_achievable: wantAchievable,
                    completed_achievements: completed,
                    is_completed: isComp,
                  };
                  changed = true;
                }
              }

              if (changed) {
                window.__macsteamQApplying = true;
                try { qc.setQueryData(userQ.queryKey, { ...user, achievements: nextAch, groups: nextGroups }); }
                finally { window.__macsteamQApplying = false; }
              }
            }
          };

          window.__macsteamApplyForApp = applyForApp;
          if (!window.__macsteamQCSubscribedV2) {
            window.__macsteamQCSubscribedV2 = true;
            qc.getQueryCache().subscribe((event) => {
              if (window.__macsteamQApplying) return;
              const key = event && event.query && event.query.queryKey;
              if (!Array.isArray(key) || key[0] !== "achievements") return;
              if (key[2] !== "user_achievements" && key[2] !== "local_user_achievements" && key[2] !== "schema" && key[2] !== "schema_v2") return;
              if (typeof window.__macsteamApplyForApp === "function") {
                window.__macsteamApplyForApp(String(key[1]));
              }
            });
          }

          const ids = new Set([
            ...(window.__macsteamAchConfigured || []),
            ...Object.keys(window.__macsteamAchSpoofMap || {}),
            ...Object.keys(window.__macsteamAchHiddenMap || {}),
            ...Object.keys(window.__macsteamAchAdded || {}),
          ]);
          for (const acct of Object.values(window.__macsteamAchEarnedByAcct || {})) {
            for (const id of Object.keys(acct || {})) ids.add(id);
          }
          for (const id of ids) applyForApp(id);
          return "installed";
        })()
        """
    }
}
