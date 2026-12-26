// Unlock lua parser
import Foundation

struct LuaEntry {
    var id: Int        // app id or depot id
    var key: String?   // nil if addappid had no key argument
    var name: String?  // trailing "-- comment" on this line, if any
    var heading: String?  // "-- <Name> (AppID: N)" header line immediately above
    var ownerHint: Int? = nil // resolved owner app ID when parsed with section context
}

struct LuaManifestRef: Hashable {
    var depotID: Int
    var manifestGID: String

    var fileName: String { "\(depotID)_\(manifestGID).manifest" }
}

struct LuaScript {
    var entries: [LuaEntry] = []   // in file order; entries[0] is the main app
    var manifests: [LuaManifestRef] = []

    var mainAppID: Int? { entries.first?.id }

    var depotKeys: [(depotID: Int, key: String)] {
        entries.compactMap { e in e.key.map { (e.id, $0) } }
    }

    var appNames: [Int: String] {
        let main = mainAppID
        var names: [Int: String] = [:]
        for e in entries {
            if e.id == main {
                if names[e.id] == nil, let n = e.name, !n.isEmpty { names[e.id] = n }
                continue
            }
            if e.key != nil { continue }                 // keyed depot: never an app name
            if names[e.id] != nil { continue }
            if let n = e.name, !n.isEmpty { names[e.id] = n }
            else if let h = e.heading, !h.isEmpty { names[e.id] = h }
        }
        return names
    }

    var parentByApp: [Int: Int] {
        guard let main = mainAppID else { return [:] }
        return Dictionary(uniqueKeysWithValues: dlcAppIDs.map { ($0, main) })
    }

    var dlcAppIDs: [Int] {
        let main = mainAppID
        var seen = Set<Int>()
        var result: [Int] = []
        for e in entries {
            if e.id == main { continue }
            if e.key != nil { continue }
            if seen.insert(e.id).inserted { result.append(e.id) }
        }
        return result
    }

    var depotOwner: [Int: Int] {
        guard let main = mainAppID else { return [:] }
        var owner: [Int: Int] = [:]
        var current = main
        for (idx, e) in entries.enumerated() {
            if e.key == nil {
                if e.id == main {
                    current = main
                } else if let hint = e.ownerHint {
                    current = hint
                } else if e.heading != nil {
                    current = e.id
                } else if let nextKeyed = entries[(idx + 1)...].first(where: { $0.key != nil }),
                          nextKeyed.id >= e.id && nextKeyed.id <= e.id + 9 {
                    // Commentless DLC block: only attribute subsequent depots to this DLC
                    // when the next keyed depot matches its ID range (avoiding base depots
                    // that appear after a list of keyless DLCs).
                    current = e.id
                } else {
                    current = main
                }
                continue
            }
            if e.id == main {
                owner[e.id] = main
                current = main
            } else if let hint = e.ownerHint {
                owner[e.id] = hint
            } else {
                owner[e.id] = current
            }
        }
        return owner
    }
}

enum LuaManifestParser {
    static func containsAddApp(_ rawText: String) -> Bool {
        let pattern = #"(?m)^\s*addappid\s*\(\s*\d+"#
        return rawText.range(of: pattern, options: .regularExpression) != nil
    }

    // Matches:
    //   addappid(id)
    //   addappid(id, 0)
    //   addappid(id, 1, "hexkey") / addappid(id, 1, 'hexkey')
    //   addappid(id, "hexkey") / addappid(id, 'hexkey')
    private static let addAppRe = try! NSRegularExpression(
        pattern: #"addappid\s*\(\s*(\d+)\s*(?:,\s*(?:\d+\s*(?:,\s*["']([0-9a-fA-F]+)["']\s*)?|["']([0-9a-fA-F]+)["']\s*))?\)"#
    )
    private static let setManifestRe = try! NSRegularExpression(
        pattern: #"setManifestid\s*\(\s*(\d+)\s*,\s*["'](\d+)["']\s*(?:,\s*\d+\s*)?\)"#
    )

    private static let headingRe = try! NSRegularExpression(
        pattern: #"^(.*?)\s*\(AppID:\s*(\d+)\s*\)\s*$"#
    )

    private enum SectionKind {
        case unspecified
        case main
        case shared
        case dlcWithDepots
        case dlcKeyless
    }

    private static func classifySection(_ comment: String) -> SectionKind? {
        let lower = comment.lowercased()
        if lower.contains("shared depot") || lower.contains("runtimes / launchers") {
            return .shared
        }
        if lower.contains("main app") || lower.contains("main depot") || lower.contains("base depot") {
            return .main
        }
        if lower.contains("no depot key") || lower.contains("without dedicated depot")
            || lower.contains("without depot") {
            return .dlcKeyless
        }
        if lower.contains("with depot key") || lower.contains("with dedicated depot") {
            return .dlcWithDepots
        }
        return nil
    }

    static func parse(_ rawText: String) -> LuaScript {
        var script = LuaScript()

        var pendingHeading: (id: Int, name: String)? = nil
        var section: SectionKind = .unspecified
        var sectionOwner: Int? = nil

        for rawLine in rawText.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)
            let code: String
            var comment: String? = nil
            if let r = line.range(of: "--") {
                code = String(line[line.startIndex..<r.lowerBound])
                let c = line[r.upperBound...].trimmingCharacters(in: .whitespaces)
                comment = c.isEmpty ? nil : c
            } else {
                code = line
            }

            if code.trimmingCharacters(in: .whitespaces).isEmpty {
                if let c = comment {
                    let cns = c as NSString
                    if let hm = headingRe.firstMatch(in: c, range: NSRange(location: 0, length: cns.length)),
                       let hid = Int(cns.substring(with: hm.range(at: 2))) {
                        let name = cns.substring(with: hm.range(at: 1)).trimmingCharacters(in: .whitespaces)
                        pendingHeading = name.isEmpty ? nil : (hid, name)
                    } else {
                        pendingHeading = nil
                        if let nextSection = classifySection(c) {
                            section = nextSection
                            if nextSection == .main || nextSection == .shared || nextSection == .dlcKeyless {
                                sectionOwner = nil
                            }
                        }
                    }
                }
                continue
            }

            let ns = code as NSString
            let full = NSRange(location: 0, length: ns.length)

            let addMatches = addAppRe.matches(in: code, range: full)
            if !addMatches.isEmpty {
                for m in addMatches {
                    guard let id = Int(ns.substring(with: m.range(at: 1))) else { continue }
                    var key: String? = nil
                    for groupIdx in [2, 3] {
                        let kr = m.range(at: groupIdx)
                        if kr.location != NSNotFound {
                            let k = ns.substring(with: kr)
                            if !k.isEmpty { key = k.lowercased(); break }
                        }
                    }
                    var heading: String? = nil
                    if key == nil, let p = pendingHeading, p.id == id { heading = p.name }
                    pendingHeading = nil

                    let main = script.entries.first?.id ?? id
                    var ownerHint: Int? = nil
                    if key == nil {
                        if id == main {
                            sectionOwner = nil
                            ownerHint = main
                        } else if section == .dlcKeyless {
                            ownerHint = main
                        } else if section == .dlcWithDepots || heading != nil {
                            sectionOwner = id
                            ownerHint = id
                        }
                    } else {
                        if section == .main || section == .shared || section == .dlcKeyless {
                            ownerHint = main
                        } else if let so = sectionOwner {
                            ownerHint = so
                        }
                    }

                    script.entries.append(LuaEntry(
                        id: id,
                        key: key,
                        name: addMatches.count == 1 ? comment : nil,
                        heading: heading,
                        ownerHint: ownerHint
                    ))
                }
            } else {
                pendingHeading = nil
            }

            for m in setManifestRe.matches(in: code, range: full) {
                guard let depot = Int(ns.substring(with: m.range(at: 1))) else { continue }
                let gid = ns.substring(with: m.range(at: 2))
                script.manifests.append(LuaManifestRef(depotID: depot, manifestGID: gid))
            }
        }

        return script
    }
}
