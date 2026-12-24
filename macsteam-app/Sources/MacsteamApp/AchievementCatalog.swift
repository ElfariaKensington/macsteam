// Reads Steam's achievement schema and builds the right-click picker.
import AppKit

struct AchievementDefinition: Equatable, Identifiable {
    let id: String
    let statID: UInt32
    let bit: Int
    let name: String
    let detail: String
    let hidden: Bool
    let permission: Int
}

enum AchievementCatalogError: LocalizedError {
    case schemaMissing
    case schemaUnreadable
    case noAchievements

    var errorDescription: String? {
        switch self {
        case .schemaMissing:
            return "Steam has not saved this game's achievement schema yet. "
                + "macSteam tried Steam's own schema source. Restart Steam and try again; "
                + "if it still fails, launch the game once."
        case .schemaUnreadable:
            return "Steam's achievement schema for this game could not be read."
        case .noAchievements:
            return "This game's schema does not define any achievements."
        }
    }
}

enum AchievementCatalog {
    // Matches SX_ACH_FALLBACK_UNLOCK_TIME in the native stats writer.
    static let manualUnlockTimestamp = 1191999600

    static func schemaURL(appID: Int) -> URL {
        Paths.steamRoot.appendingPathComponent("appcache/stats/UserGameStatsSchema_\(appID).bin")
    }

    static func load(appID: Int) throws -> [AchievementDefinition] {
        guard let data = try? Data(contentsOf: schemaURL(appID: appID)) else {
            throw AchievementCatalogError.schemaMissing
        }
        let root: BKVNode
        do {
            root = try BKV.parse(data)
        } catch {
            throw AchievementCatalogError.schemaUnreadable
        }
        let definitions = parse(root)
        guard !definitions.isEmpty else { throw AchievementCatalogError.noAchievements }
        return definitions
    }

    static func cachedUnlockTimes(at url: URL, definitions: [AchievementDefinition]) -> [String: Int]? {
        guard let data = try? Data(contentsOf: url), let cache = try? BKV.parse(data) else {
            return nil
        }
        var unlocked: [String: Int] = [:]
        for definition in definitions {
            guard (0..<32).contains(definition.bit),
                  let stat = cache.child(String(definition.statID)),
                  let mask = stat.child("data")?.intValue,
                  UInt32(truncatingIfNeeded: mask) & (1 << definition.bit) != 0 else { continue }
            unlocked[definition.id] = Int(stat.child("AchievementTimes")?
                .child(String(definition.bit))?.intValue ?? 0)
        }
        return unlocked
    }

    static func earnedIDs(appID: Int, definitions: [AchievementDefinition],
                          steamRoot: URL = Paths.steamRoot,
                          lockedIDs: Set<String>? = nil) -> Set<String> {
        guard let accountID = SteamLibrary.recentAccountID(steamRoot: steamRoot) else { return [] }
        let url = steamRoot.appendingPathComponent("appcache/stats/UserGameStats_\(accountID)_\(appID).bin")
        guard let unlocked = cachedUnlockTimes(at: url, definitions: definitions) else { return [] }
        let locked = lockedIDs ?? (steamRoot.standardizedFileURL == Paths.steamRoot.standardizedFileURL
            ? Set(AchievementSpoofState.lockedMap()[String(appID)] ?? [])
            : [])
        let journal = AchievementSpoofState.records().filter {
            $0.accountID == accountID && $0.appID == appID
        }
        return Set(definitions.compactMap { definition -> String? in
            if locked.contains(definition.id) { return nil }
            guard let time = unlocked[definition.id], time != manualUnlockTimestamp else { return nil }
            let pendingManualUnlock = time <= 0 && journal.contains {
                $0.statID == definition.statID && $0.spoofedMask & (1 << definition.bit) != 0
            }
            return pendingManualUnlock ? nil : definition.id
        })
    }

    /// Clears selected achievement bits and unlock timestamps from the local
    /// UserGameStats cache file so unchecking already-unlocked achievements works locally.
    static func clearLocalUnlocks(appID: Int, ids: Set<String>,
                                  definitions: [AchievementDefinition],
                                  steamRoot: URL = Paths.steamRoot) throws -> Int {
        guard !ids.isEmpty,
              let accountID = SteamLibrary.recentAccountID(steamRoot: steamRoot) else { return 0 }
        let url = steamRoot.appendingPathComponent("appcache/stats/UserGameStats_\(accountID)_\(appID).bin")
        guard let raw = try? Data(contentsOf: url),
              case .section(var rootChildren) = try? BKV.parse(raw) else { return 0 }

        var byStat: [UInt32: [Int]] = [:]
        for def in definitions where ids.contains(def.id) && (0..<32).contains(def.bit) {
            byStat[def.statID, default: []].append(def.bit)
        }
        guard !byStat.isEmpty else { return 0 }

        var cleared = 0
        for i in rootChildren.indices {
            guard let statID = UInt32(rootChildren[i].0),
                  let bitsToClear = byStat[statID],
                  case .section(var statChildren) = rootChildren[i].1 else { continue }

            var statClearedBits: Set<Int> = []
            for j in statChildren.indices {
                if statChildren[j].0 == "data", case .int(let mask) = statChildren[j].1 {
                    var updated = UInt32(bitPattern: mask)
                    for bit in bitsToClear {
                        let flag = UInt32(1) << UInt32(bit)
                        if updated & flag != 0 {
                            updated &= ~flag
                            statClearedBits.insert(bit)
                        }
                    }
                    if !statClearedBits.isEmpty {
                        statChildren[j].1 = .int(Int32(bitPattern: updated))
                    }
                }
            }
            if !statClearedBits.isEmpty {
                for j in statChildren.indices where statChildren[j].0 == "AchievementTimes" {
                    if case .section(let times) = statChildren[j].1 {
                        let filtered = times.filter { entry in
                            guard let bit = Int(entry.0) else { return true }
                            return !statClearedBits.contains(bit)
                        }
                        statChildren[j].1 = .section(filtered)
                    }
                }
                rootChildren[i].1 = .section(statChildren)
                cleared += statClearedBits.count
            }
        }
        guard cleared > 0 else { return 0 }
        let encoded = BKV.serialize(.section(rootChildren), rootName: "cache")
        try encoded.write(to: url, options: .atomic)
        return cleared
    }

    static func parse(_ root: BKVNode) -> [AchievementDefinition] {
        guard let stats = root.child("stats")?.children else { return [] }
        var definitions: [AchievementDefinition] = []

        for (statName, statNode) in stats {
            guard let statID = UInt32(statName), isAchievementStat(statNode) else { continue }
            var nextBit = 0

            for (childName, childNode) in statNode.children ?? [] {
                guard childName == "bits", let bits = childNode.children else { continue }
                for (bitName, bitNode) in bits {
                    let bit = Int(bitName) ?? nextBit
                    nextBit += 1

                    guard bit < 32,
                          let id = bitNode.child("name")?.stringValue,
                          !id.isEmpty else { continue }

                    let display = bitNode.child("display")
                    let name = localized(display?.child("name")) ?? id
                    let detail = localized(display?.child("desc")) ?? ""
                    let hidden = (display?.child("hidden")?.intValue ?? 0) != 0
                    let permission = Int(bitNode.child("permission")?.intValue ?? 0)

                    definitions.append(AchievementDefinition(
                        id: id,
                        statID: statID,
                        bit: bit,
                        name: name,
                        detail: detail,
                        hidden: hidden,
                        permission: permission))
                }
            }
        }
        return definitions.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    private static func isAchievementStat(_ stat: BKVNode) -> Bool {
        if let type = stat.child("type") {
            if let text = type.stringValue {
                return text.caseInsensitiveCompare("ACHIEVEMENTS") == .orderedSame ||
                    text.caseInsensitiveCompare("GROUPACHIEVEMENTS") == .orderedSame
            }
            if let raw = type.intValue {
                return raw == 4 || raw == 5
            }
        }
        if let raw = stat.child("type_int")?.intValue {
            return raw == 4 || raw == 5
        }
        return false
    }

    private static func localized(_ node: BKVNode?) -> String? {
        guard let node else { return nil }
        if let value = node.stringValue, !value.isEmpty { return value }
        if let value = node.child("english")?.stringValue, !value.isEmpty { return value }
        if let value = node.child("token")?.stringValue, !value.isEmpty { return value }
        return nil
    }
}

@MainActor
final class AchievementRowCell: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("macsteam-achievement-row")

    let checkbox = GlassButton(checkboxWithTitle: "", target: nil, action: nil)
    private let titleLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)

        checkbox.controlSize = .regular

        titleLabel.font = Typography.body
        titleLabel.textColor = .labelColor
        titleLabel.alignment = .left
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1

        detailLabel.font = Typography.caption
        detailLabel.textColor = Colors.secondaryText
        detailLabel.alignment = .left
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.maximumNumberOfLines = 1

        checkbox.glassKind = 4
        addSubview(checkbox)
        addSubview(titleLabel)
        addSubview(detailLabel)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()

        let checkboxSize: CGFloat = 20
        checkbox.frame = NSRect(x: 6,
                                y: (bounds.height - checkboxSize) / 2,
                                width: checkboxSize,
                                height: checkboxSize)

        let textX = checkbox.frame.maxX + 8
        let textWidth = max(0, bounds.width - textX - 6)
        if detailLabel.isHidden {
            titleLabel.frame = NSRect(x: textX,
                                      y: (bounds.height - 18) / 2,
                                      width: textWidth,
                                      height: 18)
        } else {
            titleLabel.frame = NSRect(x: textX,
                                      y: bounds.height - 7 - 18,
                                      width: textWidth,
                                      height: 18)
            detailLabel.frame = NSRect(x: textX,
                                       y: 5,
                                       width: textWidth,
                                       height: 16)
        }
    }

    func configure(definition: AchievementDefinition, selected: Bool, tag: Int,
                   target: AnyObject, action: Selector) {
        checkbox.state = selected ? .on : .off
        checkbox.tag = tag
        checkbox.target = target
        checkbox.action = action
        checkbox.setAccessibilityLabel(definition.name)
        checkbox.setAccessibilityHelp(definition.detail)

        titleLabel.stringValue = definition.name
        var detail = definition.detail.trimmingCharacters(in: .whitespacesAndNewlines)
        if definition.hidden {
            detail = detail.isEmpty ? "Hidden achievement" : detail + "  ·  Hidden achievement"
        }
        detailLabel.stringValue = detail
        detailLabel.isHidden = detail.isEmpty
        needsLayout = true
        toolTip = detail.isEmpty ? definition.name : definition.name + "\n" + detail
    }
}

@MainActor
final class AchievementPicker: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate {
    let view: NSView

    private let definitions: [AchievementDefinition]
    private let search = GlassSearchField()
    private var visible: [Int]
    private let empty = NSTextField(labelWithString: "No matching achievements")
    private var selected: Set<String>
    private let countLabel = NSTextField(labelWithString: "")
    private let uploadCheckbox = GlassButton(
        checkboxWithTitle: "Upload to Steam profile (owned games only)",
        target: nil, action: nil)
    private let tableView = NSTableView()

    init(definitions: [AchievementDefinition], selected: Set<String>) {
        self.definitions = definitions
        visible = Array(definitions.indices)
        self.selected = selected
        view = NSView()
        super.init()
        view.wantsLayer = true
        view.clipsToBounds = false
        view.layer?.masksToBounds = false
        uploadCheckbox.glassKind = 4

        let scroll = makeScrollView()
        scroll.automaticallyAdjustsContentInsets = false
        scroll.drawsBackground = true
        scroll.backgroundColor = Colors.cardFill
        scroll.applyCardSurface()
        scroll.layer?.masksToBounds = true
        tableView.headerView = nil
        tableView.rowHeight = 46
        tableView.intercellSpacing = .zero
        tableView.backgroundColor = .clear
        tableView.selectionHighlightStyle = .none
        tableView.allowsEmptySelection = true
        tableView.allowsMultipleSelection = false
        tableView.usesAutomaticRowHeights = false
        tableView.style = .inset
        tableView.wantsLayer = true
        tableView.dataSource = self
        tableView.delegate = self

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("achievement"))
        column.width = 450
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        tableView.autoresizingMask = [.width]
        scroll.documentView = tableView
        tableView.reloadData()

        search.delegate = self
        search.sendsSearchStringImmediately = true
        search.placeholderString = "Search achievements"
        search.setAccessibilityLabel("Search achievements")
        search.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        search.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let selectAll = GlassButton(title: "All", target: self, action: #selector(selectAll))
        selectAll.applyCapsuleStyle()
        selectAll.setContentHuggingPriority(.required, for: .horizontal)
        selectAll.setContentCompressionResistancePriority(.required, for: .horizontal)
        let selectNone = GlassButton(title: "None", target: self, action: #selector(selectNone))
        selectNone.applyCapsuleStyle()
        selectNone.setContentHuggingPriority(.required, for: .horizontal)
        selectNone.setContentCompressionResistancePriority(.required, for: .horizontal)
        countLabel.alignment = .right
        countLabel.font = .systemFont(ofSize: 12, weight: .medium)
        countLabel.textColor = .secondaryLabelColor
        countLabel.setContentHuggingPriority(.required, for: .horizontal)
        countLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        selectAll.toolTip = "Select all visible achievements"
        selectNone.toolTip = "Clear visible achievements"
        selectAll.setAccessibilityLabel(selectAll.toolTip)
        selectNone.setAccessibilityLabel(selectNone.toolTip)
        let bar = NSStackView(views: [search, selectAll, selectNone, countLabel])
        bar.alignment = .centerY
        bar.spacing = 8
        bar.wantsLayer = true
        bar.clipsToBounds = false
        bar.layer?.masksToBounds = false
        let note = NSTextField(wrappingLabelWithString:
            "Changes are saved to the local Steam cache. Restart Steam to apply them. Selecting none restores the original values. Uploading also locks unselected achievements on your profile.")
        note.font = .systemFont(ofSize: 12)
        note.textColor = .secondaryLabelColor
        note.setContentCompressionResistancePriority(.required, for: .vertical)
        uploadCheckbox.font = .systemFont(ofSize: 13)
        empty.textColor = .secondaryLabelColor
        empty.isHidden = true
        for item in [bar, scroll, uploadCheckbox, note, empty] {
            item.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(item)
        }
        NSLayoutConstraint.activate([
            empty.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            empty.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            bar.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            bar.topAnchor.constraint(equalTo: view.topAnchor),
            bar.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: bar.bottomAnchor, constant: 10),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: uploadCheckbox.topAnchor, constant: -14),
            uploadCheckbox.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 2),
            uploadCheckbox.bottomAnchor.constraint(equalTo: note.topAnchor, constant: -6),
            note.leadingAnchor.constraint(equalTo: uploadCheckbox.leadingAnchor),
            note.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            note.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
        updateCount()
    }

    var selectedIDs: [String] {
        definitions.filter { selected.contains($0.id) }.map(\.id)
    }

    var uploadToProfile: Bool {
        uploadCheckbox.state == .on
    }

    func numberOfRows(in tableView: NSTableView) -> Int {
        visible.count
    }

    func controlTextDidChange(_ obj: Notification) {
        let query = search.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        visible = definitions.indices.filter {
            query.isEmpty || definitions[$0].name.localizedStandardContains(query)
                || definitions[$0].detail.localizedStandardContains(query)
        }
        empty.isHidden = !visible.isEmpty
        tableView.reloadData()
        if !visible.isEmpty { tableView.scrollRowToVisible(0) }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let cell = tableView.makeView(withIdentifier: AchievementRowCell.identifier, owner: self)
            as? AchievementRowCell ?? AchievementRowCell(frame: .zero)
        cell.identifier = AchievementRowCell.identifier
        let index = visible[row]
        cell.configure(definition: definitions[index],
                       selected: selected.contains(definitions[index].id),
                       tag: index, target: self, action: #selector(toggled(_:)))
        return cell
    }

    @objc private func toggled(_ sender: NSButton) {
        guard definitions.indices.contains(sender.tag) else { return }
        let definition = definitions[sender.tag]
        if sender.state == .on {
            selected.insert(definition.id)
        } else {
            selected.remove(definition.id)
        }
        updateCount()
    }

    @objc private func selectAll() {
        selected.formUnion(visible.map { definitions[$0].id })
        tableView.reloadData()
        updateCount()
    }

    @objc private func selectNone() {
        selected.subtract(visible.map { definitions[$0].id })
        tableView.reloadData()
        updateCount()
    }

    private func updateCount() {
        countLabel.stringValue = "\(selected.count) / \(definitions.count)"
    }
}
