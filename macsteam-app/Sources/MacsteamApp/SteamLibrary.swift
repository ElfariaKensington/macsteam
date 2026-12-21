// Find a Steam game's install folder from appmanifest files.
import Foundation

enum SteamLibrary {
    private static let loginUserRe = try! NSRegularExpression(
        pattern: #"(?ms)^[ \t]*"(\d{17})"\s*\{(.*?)^[ \t]*\}"#)
    private static let recentLoginRe = try! NSRegularExpression(
        pattern: #"(?im)^\s*"MostRecent"[ \t]+"1""#)
    private static let loginTimestampRe = try! NSRegularExpression(
        pattern: #"(?im)^\s*"Timestamp"[ \t]+"(\d+)""#)
    private static let pathRe = try! NSRegularExpression(pattern: #""path"\s+"([^"]+)""#)
    private static let installDirRe = try! NSRegularExpression(pattern: #""installdir"\s+"([^"]+)""#)
    private static let nameRe = try! NSRegularExpression(pattern: #""name"\s+"([^"]+)""#)

    static func recentAccountID(steamRoot: URL) -> UInt32? {
        let file = steamRoot.appendingPathComponent("config/loginusers.vdf")
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        let users = loginUserRe.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .compactMap { match -> (id: UInt32, recent: Bool, timestamp: UInt64)? in
                let source = text as NSString
                let base: UInt64 = 76561197960265728
                guard let steamID = UInt64(source.substring(with: match.range(at: 1))), steamID > base,
                      let id = UInt32(exactly: steamID - base) else { return nil }
                let fields = source.substring(with: match.range(at: 2)) as NSString
                let range = NSRange(location: 0, length: fields.length)
                let recent = recentLoginRe.firstMatch(in: fields as String, range: range) != nil
                let timestamp = loginTimestampRe.firstMatch(in: fields as String, range: range)
                    .flatMap { UInt64(fields.substring(with: $0.range(at: 1))) } ?? 0
                return (id, recent, timestamp)
            }
        let recent = users.filter(\.recent)
        if recent.count == 1 { return recent.first?.id }
        if users.count == 1 { return users.first?.id }
        guard let latest = users.map(\.timestamp).max(), latest > 0 else { return nil }
        let matches = users.filter { $0.timestamp == latest }
        return matches.count == 1 ? matches.first?.id : nil
    }

    static func installDir(appID: Int,
                           steamRoot: URL = Paths.steamRoot,
                           fm: FileManager = .default) -> URL? {
        for root in libraryRoots(steamRoot: steamRoot, fm: fm) {
            let steamapps = root.appendingPathComponent("steamapps", isDirectory: true)
            let manifest = steamapps.appendingPathComponent("appmanifest_\(appID).acf")
            guard let text = try? String(contentsOf: manifest, encoding: .utf8) else { continue }
            let ns = text as NSString
            guard let match = installDirRe.firstMatch(
                in: text, range: NSRange(location: 0, length: ns.length)) else { continue }
            let dir = ns.substring(with: match.range(at: 1))
                .replacingOccurrences(of: "\\\\", with: "/")
            guard !dir.isEmpty else { continue }
            let url = steamapps.appendingPathComponent("common", isDirectory: true)
                .appendingPathComponent(dir, isDirectory: true)
            var isDir: ObjCBool = false
            if fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                return url
            }
        }
        return nil
    }

    static func appID(named name: String) -> Int? {
        let wanted = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wanted.isEmpty else { return nil }
        for root in libraryRoots() {
            let steamapps = root.appendingPathComponent("steamapps", isDirectory: true)
            guard let files = try? FileManager.default.contentsOfDirectory(
                at: steamapps, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            else { continue }
            for file in files {
                let component = file.lastPathComponent
                guard component.hasPrefix("appmanifest_"), component.hasSuffix(".acf"),
                      let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
                let ns = text as NSString
                guard let match = nameRe.firstMatch(
                    in: text, range: NSRange(location: 0, length: ns.length)) else { continue }
                let appName = ns.substring(with: match.range(at: 1))
                guard appName.caseInsensitiveCompare(wanted) == .orderedSame else { continue }
                let number = component.dropFirst("appmanifest_".count).dropLast(".acf".count)
                if let appID = Int(number) { return appID }
            }
        }
        return nil
    }

    static func libraryRoots(steamRoot: URL = Paths.steamRoot,
                             fm: FileManager = .default) -> [URL] {
        var roots: [URL] = [steamRoot]
        var seen = Set<String>([steamRoot.standardizedFileURL.path])
        let vdfs = [
            steamRoot.appendingPathComponent("steamapps/libraryfolders.vdf"),
            steamRoot.appendingPathComponent("config/libraryfolders.vdf"),
        ]
        for vdf in vdfs {
            guard let text = try? String(contentsOf: vdf, encoding: .utf8) else { continue }
            let ns = text as NSString
            for match in pathRe.matches(in: text,
                                        range: NSRange(location: 0, length: ns.length)) {
                let raw = ns.substring(with: match.range(at: 1))
                    .replacingOccurrences(of: "\\\\", with: "/")
                let url = URL(fileURLWithPath: raw, isDirectory: true)
                    .standardizedFileURL
                guard seen.insert(url.path).inserted else { continue }
                roots.append(url)
            }
        }
        return roots
    }
}
