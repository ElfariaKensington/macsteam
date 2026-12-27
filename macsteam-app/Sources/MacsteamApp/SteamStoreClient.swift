// Steam store name/art resolver
import AppKit
import CryptoKit
import Foundation

struct StoreAppInfo: Sendable, Equatable, Codable {
    let name: String
    let headerURL: String?
    var heroPath: String? = nil
    var coverPath: String? = nil
    var isDLC: Bool = false
    var parentAppID: Int? = nil
}

actor SteamStoreClient {
    static let shared = SteamStoreClient()

    private static let metadataTTL: TimeInterval = 7 * 24 * 60 * 60
    private static let imageTTL: TimeInterval = 60 * 24 * 60 * 60
    private static let imageCacheCap = 64 << 20

    private struct MetaRecord: Codable {
        let info: StoreAppInfo
        let fetchedAt: Date
    }

    private var metaCache: [Int: MetaRecord] = [:]
    private var metaLoaded = false

    private var pendingArtworkIDs = Set<Int>()
    private var artworkBatch: Task<[Int: StoreAppInfo], Never>?
    private var artworkRequests: [Int: Task<[Int: StoreAppInfo], Never>] = [:]
    private var inFlightImages: [String: Task<Data?, Never>] = [:]

    private let session: URLSession
    private let artworkDir: URL
    private let metaFile: URL

    private static let allowedHostSuffixes = [
        ".steamstatic.com",
        ".steampowered.com",
        ".steamcdn-a.akamaihd.net",
    ]

    init(artworkDir: URL = Paths.configDir.appendingPathComponent("artwork", isDirectory: true),
         session: URLSession? = nil) {
        let cfg = URLSessionConfiguration.default
        cfg.requestCachePolicy = .useProtocolCachePolicy
        cfg.urlCache = URLCache(memoryCapacity: 4 << 20, diskCapacity: 32 << 20, directory: nil)
        cfg.timeoutIntervalForRequest = 15
        self.session = session ?? URLSession(configuration: cfg)
        self.artworkDir = artworkDir
        try? FileManager.default.createDirectory(at: artworkDir, withIntermediateDirectories: true)
        metaFile = artworkDir.appendingPathComponent("metadata.json")

        Self.pruneImageCache(in: artworkDir)
    }

    // MARK: - Metadata persistence

    private func loadMetaCacheIfNeeded() {
        guard !metaLoaded else { return }
        metaLoaded = true
        guard let data = try? Data(contentsOf: metaFile),
              let decoded = try? JSONDecoder().decode([Int: MetaRecord].self, from: data) else { return }
        metaCache = decoded
    }

    private func saveMetaCache() {
        guard let data = try? JSONEncoder().encode(metaCache) else { return }
        Self.writeAtomically(data, to: metaFile)
    }

    // MARK: - Name + header resolution

    // Coalesce visible tiles into GetItems batches. Reused tiles can join an in-flight batch.
    func artworkInfo(for id: Int) async -> StoreAppInfo? {
        guard !Task.isCancelled else { return nil }
        loadMetaCacheIfNeeded()
        if let rec = metaCache[id], Date().timeIntervalSince(rec.fetchedAt) < Self.metadataTTL {
            return rec.info
        }
        if let existing = artworkRequests[id] { return await existing.value[id] }
        pendingArtworkIDs.insert(id)
        let batch = artworkBatch ?? Task {
            try? await Task.sleep(for: .milliseconds(16))
            let ids = Array(pendingArtworkIDs)
            pendingArtworkIDs.removeAll(keepingCapacity: true)
            artworkBatch = nil
            let results = await resolve(appIDs: ids)
            for id in ids { artworkRequests[id] = nil }
            return results
        }
        artworkBatch = batch
        artworkRequests[id] = batch
        return await batch.value[id]
    }

    func resolve(appIDs: [Int]) async -> [Int: StoreAppInfo] {
        let wanted = Set(appIDs.filter { $0 > 0 })
        guard !wanted.isEmpty else { return [:] }

        loadMetaCacheIfNeeded()
        let now = Date()
        var result: [Int: StoreAppInfo] = [:]
        var missing: [Int] = []
        for id in wanted {
            if let rec = metaCache[id], now.timeIntervalSince(rec.fetchedAt) < Self.metadataTTL {
                result[id] = rec.info
            } else {
                missing.append(id)
            }
        }
        guard !missing.isEmpty else { return result }

        missing.sort()
        let batchSize = 50
        var updated = false
        for start in stride(from: 0, to: missing.count, by: batchSize) {
            let chunk = Array(missing[start..<min(start + batchSize, missing.count)])
            guard let url = Self.getItemsURL(for: chunk) else { continue }
            do {
                let (data, response) = try await session.data(from: url)
                guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { continue }
                for (id, info) in Self.parseGetItems(data) {
                    metaCache[id] = MetaRecord(info: info, fetchedAt: now)
                    result[id] = info
                    updated = true
                }
            } catch {}
        }
        if updated { saveMetaCache() }
        return result
    }

    private static func getItemsURL(for appIDs: [Int]) -> URL? {
        let ids = appIDs.map { ["appid": $0] }
        let payload: [String: Any] = [
            "ids": ids,
            "context": ["language": "english", "country_code": "US"],
            "data_request": ["include_basic_info": true, "include_assets": true],
        ]
        guard let json = try? JSONSerialization.data(withJSONObject: payload),
              let jsonString = String(data: json, encoding: .utf8) else { return nil }

        var comps = URLComponents(string: "https://api.steampowered.com/IStoreBrowseService/GetItems/v1")
        comps?.queryItems = [URLQueryItem(name: "input_json", value: jsonString)]
        return comps?.url
    }

    private static func parseGetItems(_ data: Data) -> [Int: StoreAppInfo] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let response = root["response"] as? [String: Any],
              let items = response["store_items"] as? [[String: Any]] else { return [:] }

        var out: [Int: StoreAppInfo] = [:]
        for item in items {
            guard let appid = item["appid"] as? Int else { continue }
            let name = (item["name"] as? String) ?? ""
            var header: String?
            if let assets = item["assets"] as? [String: Any],
               let h = assets["header"] as? String, !h.isEmpty {
                header = "https://shared.steamstatic.com/store_item_assets/steam/apps/\(appid)/\(h)"
            }
            if name.isEmpty && header == nil { continue }
            let isDLC = (item["type"] as? Int) == 4
            var parent: Int?
            if let related = item["related_items"] as? [String: Any] {
                parent = related["parent_appid"] as? Int
            }
            let assets = item["assets"] as? [String: Any]
            out[appid] = StoreAppInfo(name: name, headerURL: header,
                                      heroPath: assets?["library_hero"] as? String,
                                      coverPath: assets?["library_capsule"] as? String,
                                      isDLC: isDLC, parentAppID: parent)
        }
        return out
    }

    // MARK: - Header images

    func imageData(for headerURL: String?) async -> Data? {
        guard let headerURL, Self.isAllowed(headerURL), let remote = URL(string: headerURL) else {
            return nil
        }

        let cacheFile = artworkDir.appendingPathComponent(Self.cacheKey(headerURL) + ".jpg")
        if let data = try? Data(contentsOf: cacheFile) {
            try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: cacheFile.path)
            return data
        }

        if let existing = inFlightImages[headerURL] { return await existing.value }

        let task = Task<Data?, Never> { [session] in
            do {
                let (data, response) = try await session.data(from: remote)
                guard let http = response as? HTTPURLResponse, http.statusCode == 200,
                      !data.isEmpty else { return nil }
                Self.writeAtomically(data, to: cacheFile)
                return data
            } catch {
                return nil
            }
        }
        inFlightImages[headerURL] = task
        let data = await task.value
        inFlightImages[headerURL] = nil
        return data
    }

    // MARK: - Helpers

    static func isAllowed(_ urlString: String) -> Bool {
        guard let url = URL(string: urlString),
              url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased() else { return false }
        return allowedHostSuffixes.contains { host == String($0.dropFirst()) || host.hasSuffix($0) }
    }

    private static func cacheKey(_ urlString: String) -> String {
        let digest = SHA256.hash(data: Data(urlString.utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    private static func writeAtomically(_ data: Data, to url: URL) {
        try? data.write(to: url, options: .atomic)
    }

    private static func pruneImageCache(in dir: URL) {
        Task.detached(priority: .utility) {
            let fm = FileManager.default
            let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey, .isRegularFileKey]
            guard let entries = try? fm.contentsOfDirectory(
                at: dir, includingPropertiesForKeys: keys, options: .skipsHiddenFiles) else { return }

            struct Item { let url: URL; let mtime: Date; let size: Int }
            let now = Date()
            var items: [Item] = []
            for url in entries where url.pathExtension == "jpg" {
                guard let vals = try? url.resourceValues(forKeys: Set(keys)),
                      vals.isRegularFile == true else { continue }
                let mtime = vals.contentModificationDate ?? .distantPast
                let size = vals.fileSize ?? 0
                if now.timeIntervalSince(mtime) > Self.imageTTL {
                    try? fm.removeItem(at: url)
                } else {
                    items.append(Item(url: url, mtime: mtime, size: size))
                }
            }

            var total = items.reduce(0) { $0 + $1.size }
            guard total > Self.imageCacheCap else { return }
            for item in items.sorted(by: { $0.mtime < $1.mtime }) {
                try? fm.removeItem(at: item.url)
                total -= item.size
                if total <= Self.imageCacheCap { break }
            }
        }
    }
    nonisolated static func cachedDiskData(for headerURL: String?) -> Data? {
        guard let headerURL, isAllowed(headerURL) else { return nil }
        let file = Paths.configDir
            .appendingPathComponent("artwork", isDirectory: true)
            .appendingPathComponent(cacheKey(headerURL) + ".jpg")
        return try? Data(contentsOf: file)
    }
}

@MainActor
final class StoreArtLoader {
    private var resolved: [Int: StoreAppInfo] = [:]
    private let images: NSCache<NSNumber, NSImage> = {
        let cache = NSCache<NSNumber, NSImage>()
        cache.totalCostLimit = 12 * 1024 * 1024
        cache.countLimit = 48
        return cache
    }()
    private var loadingImages: Set<Int> = []

    func name(for appID: Int) -> String? {
        let n = resolved[appID]?.name
        return (n?.isEmpty == false) ? n : nil
    }

    func cachedImage(for appID: Int) -> NSImage? {
        images.object(forKey: NSNumber(value: appID))
    }

    func image(for appID: Int) -> NSImage? {
        let key = NSNumber(value: appID)
        if let cached = images.object(forKey: key) { return cached }
        if let headerURL = resolved[appID]?.headerURL,
           let data = SteamStoreClient.cachedDiskData(for: headerURL),
           let (img, cost) = Self.decodeWithCost(data, targetWidth: 616) {
            images.setObject(img, forKey: key, cost: cost)
            return img
        }
        return nil
    }

    @discardableResult
    func requestImage(for appID: Int, artWidth: CGFloat,
                      onImage: @escaping (Int, NSImage) -> Void) -> NSImage? {
        if let cached = image(for: appID) { return cached }
        if let info = resolved[appID] {
            loadImage(appID: appID, headerURL: info.headerURL, targetWidth: artWidth, onImage: onImage)
        }
        return nil
    }

    private func loadImage(appID: Int, headerURL: String?, targetWidth: CGFloat,
                           onImage: @escaping (Int, NSImage) -> Void) {
        let key = NSNumber(value: appID)
        guard headerURL != nil, images.object(forKey: key) == nil,
              loadingImages.insert(appID).inserted else { return }
        Task { [weak self] in
            let data = await SteamStoreClient.shared.imageData(for: headerURL)
            guard let self else { return }
            self.loadingImages.remove(appID)
            guard let data else { return }
            if targetWidth > 0, let (img, cost) = Self.decodeWithCost(data, targetWidth: targetWidth) {
                self.images.setObject(img, forKey: key, cost: cost)
                onImage(appID, img)
            } else if let img = NSImage(data: data) {
                let cost = max(4096, Int(img.size.width * img.size.height * 4))
                self.images.setObject(img, forKey: key, cost: cost)
                onImage(appID, img)
            }
        }
    }

    func resolveNames(_ appIDs: [Int], onName: @escaping (Int, String) -> Void) {
        let ids = appIDs.filter { $0 > 0 }
        guard !ids.isEmpty else { return }
        for id in ids {
            if let n = name(for: id) { onName(id, n) }
        }
        let need = ids.filter { resolved[$0] == nil }
        guard !need.isEmpty else { return }
        Task { [weak self] in
            let infos = await SteamStoreClient.shared.resolve(appIDs: need)
            guard let self else { return }
            for (id, info) in infos {
                self.resolved[id] = info
                if !info.name.isEmpty { onName(id, info.name) }
            }
        }
    }

    func load(_ appIDs: [Int], artWidth: CGFloat,
              onName: @escaping (Int, String) -> Void,
              onArt: @escaping (Int, NSImage) -> Void) {
        let ids = appIDs.filter { $0 > 0 }
        guard !ids.isEmpty else { return }
        for id in ids {
            if let n = name(for: id) { onName(id, n) }
            if let img = image(for: id) { onArt(id, img) }
            else if let info = resolved[id] {
                loadImage(appID: id, headerURL: info.headerURL,
                          targetWidth: artWidth, onImage: onArt)
            }
        }
        let need = ids.filter { resolved[$0] == nil }
        guard !need.isEmpty else { return }
        Task { [weak self] in
            let infos = await SteamStoreClient.shared.resolve(appIDs: need)
            guard let self else { return }
            for (id, info) in infos {
                self.resolved[id] = info
                if !info.name.isEmpty { onName(id, info.name) }
            }
            for (id, info) in infos {
                if let img = self.image(for: id) {
                    onArt(id, img)
                } else {
                    self.loadImage(appID: id, headerURL: info.headerURL,
                                   targetWidth: artWidth, onImage: onArt)
                }
            }
        }
    }

    private static func decodeWithCost(_ data: Data, targetWidth: CGFloat) -> (NSImage, Int)? {
        if targetWidth > 0, let source = CGImageSourceCreateWithData(data as CFData, nil) {
            let maxPx = max(64, Int(ceil(targetWidth)))
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPx
            ]
            if let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                let img = NSImage(cgImage: cg, size: NSSize(width: cg.width, height: cg.height))
                return (img, cg.bytesPerRow * cg.height)
            }
        }
        guard let src = NSBitmapImageRep(data: data) else { return nil }
        let img = NSImage(size: NSSize(width: src.pixelsWide, height: src.pixelsHigh))
        img.addRepresentation(src)
        return (img, src.bytesPerRow * src.pixelsHigh)
    }

    static func decode(_ data: Data, targetWidth: CGFloat) -> NSImage? {
        decodeWithCost(data, targetWidth: targetWidth)?.0
    }
}
