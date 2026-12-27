// Apps-pane game list
import AppKit

// Reference types so NSOutlineView can key item lookup off object identity.
@MainActor
final class AppNode: NSObject {
    let appID: Int
    var dlc: [DLCNode]
    init(appID: Int, dlc: [DLCNode] = []) { self.appID = appID; self.dlc = dlc }
}

@MainActor
final class DLCNode: NSObject {
    let appID: Int
    init(appID: Int) { self.appID = appID }
}

@MainActor
final class AppCardListView: NSObject, NSOutlineViewDataSource, NSOutlineViewDelegate {
    let listView: NSView

    private let outline = DeletingOutlineView()
    private let store: ConfigStore

    private var appIDs: [Int] { store.config.apps }
    private(set) var games: [AppNode] = []
    private(set) var filteredGames: [AppNode] = []
    private var query = ""
    private var reloading = false
    private var expandedBeforeSearch: Set<Int>?

    var onChange: (() -> Void)?
    var onFixes: ((Int) -> Void)?
    var onDLC: ((Int) -> Void)?
    var onEdit: ((Int, GameEditor.Kind) -> Void)?
    var onMetadata: ((Int) -> Void)?

    var selectedID: Int? {
        guard outline.numberOfSelectedRows == 1 else { return nil }
        return rowAppID(outline.selectedRow)
    }

    private let art = StoreArtLoader()

    private var emptyState: EmptyStateView!
    private let noResults = EmptyStateView(symbol: "magnifyingglass",
                                           prompt: "No matching games",
                                           hint: "Try another name or App ID.")

    private static let minRowHeight: CGFloat = 48
    private static let maxRowHeight: CGFloat = 160
    // 90 lands on the 4th of 9 ticks (48...160, 14 apart), the native "return to default".
    private static let defaultRowHeight: CGFloat = 90
    private static let snapDistance: CGFloat = 3
    private static let artInset: CGFloat = 8
    private static let artAspect: CGFloat = 460.0 / 215.0
    static let rowHeightDefaultsKey = "AppsRowHeight"

    // Import can push its size here; a live view already read the default at init, so
    // this notification lets it re-read now instead of at relaunch.
    static let rowHeightChanged = Notification.Name("AppsRowHeightChanged")

    private var rowHeight: CGFloat = AppCardListView.defaultRowHeight
    private var artHeight: CGFloat { rowHeight - 2 * Self.artInset }
    private var artWidth: CGFloat { (artHeight * Self.artAspect).rounded() }
    // Decode at 2x the max width so resizing up never blurs.
    private static var decodeWidth: CGFloat {
        ((maxRowHeight - 2 * artInset) * artAspect * 2).rounded()
    }

    private static let cellID = NSUserInterfaceItemIdentifier("AppRowCell")

    var performRemoval: ((_ ids: [Int]) -> Bool)?
    var confirmRemoval: ((_ removed: [Int]) -> Bool)?

    private let sizeSlider = ResettableSlider()

    deinit { NotificationCenter.default.removeObserver(self) }

    init(store: ConfigStore) {
        self.store = store
        self.rowHeight = Self.loadRowHeight()

        let scroll = NSScrollView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.hasVerticalScroller = true
        scroll.automaticallyAdjustsContentInsets = false
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.drawsBackground = false

        outline.headerView = nil
        outline.rowHeight = rowHeight
        outline.rowSizeStyle = .custom
        outline.style = .inset
        outline.selectionHighlightStyle = .regular
        outline.allowsMultipleSelection = true
        outline.allowsEmptySelection = true
        outline.usesAutomaticRowHeights = false
        outline.floatsGroupRows = false
        outline.indentationPerLevel = 6
        outline.autoresizesOutlineColumn = false
        let col = NSTableColumn(identifier: .init("app"))
        col.resizingMask = .autoresizingMask
        outline.addTableColumn(col)
        outline.outlineTableColumn = col
        outline.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        scroll.documentView = outline

        let list = NSView()
        list.translatesAutoresizingMaskIntoConstraints = false

        emptyState = EmptyStateView(symbol: "square.stack.3d.up",
                                    prompt: "No games yet",
                                    hint: "Import a game to add it.")
        emptyState.isHidden = !store.config.apps.isEmpty

        let sizeBar = makeSizeSliderBar(
            slider: sizeSlider,
            min: Self.minRowHeight, max: Self.maxRowHeight,
            defaultValue: Self.defaultRowHeight,
            currentValue: rowHeight,
            accessibilityLabel: "Game row size",
            smallGlyphSize: 12, largeGlyphSize: 18)

        let footerDivider = NSBox()
        footerDivider.boxType = .separator
        footerDivider.translatesAutoresizingMaskIntoConstraints = false

        list.addSubview(scroll)
        list.addSubview(footerDivider)
        list.addSubview(sizeBar)
        list.addSubview(emptyState)
        list.addSubview(noResults)
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: list.topAnchor),
            scroll.leadingAnchor.constraint(equalTo: list.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: list.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: footerDivider.topAnchor),

            footerDivider.heightAnchor.constraint(equalToConstant: 1),
            footerDivider.leadingAnchor.constraint(equalTo: list.leadingAnchor),
            footerDivider.trailingAnchor.constraint(equalTo: list.trailingAnchor),
            footerDivider.bottomAnchor.constraint(equalTo: sizeBar.topAnchor, constant: -8),

            sizeBar.leadingAnchor.constraint(equalTo: list.leadingAnchor),
            sizeBar.trailingAnchor.constraint(lessThanOrEqualTo: list.trailingAnchor),
            sizeBar.bottomAnchor.constraint(equalTo: list.bottomAnchor),

            emptyState.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            emptyState.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            noResults.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            noResults.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
        ])

        self.listView = list
        super.init()

        sizeSlider.target = self
        sizeSlider.action = #selector(sizeSliderChanged)

        NotificationCenter.default.addObserver(
            self, selector: #selector(externalRowHeightChanged),
            name: Self.rowHeightChanged, object: nil)

        outline.dataSource = self
        outline.delegate = self
        outline.onDeleteKey = { [weak self] in self?.removeSelected() }
        outline.menu = makeContextMenu()

        reloadTree()
        resolveAll()
    }

    // MARK: - row size

    @objc private func sizeSliderChanged() {
        let h = sizeSlider.snappedValue(min: Self.minRowHeight, max: Self.maxRowHeight,
                                        snapDistance: Self.snapDistance)
        guard h != rowHeight else { return }
        rowHeight = h
        applyRowHeight()
    }

    // Import already wrote the new value to defaults, so adopt it directly (no persist).
    @objc private func externalRowHeightChanged() {
        let h = Self.loadRowHeight()
        guard h != rowHeight else { return }
        rowHeight = h
        sizeSlider.doubleValue = Double(h)
        outline.rowHeight = h
        reloadRows()
    }

    private func applyRowHeight() {
        outline.rowHeight = rowHeight
        reloadRows()
        UserDefaults.standard.set(Double(rowHeight), forKey: Self.rowHeightDefaultsKey)
    }

    private static func loadRowHeight() -> CGFloat {
        let stored = UserDefaults.standard.double(forKey: rowHeightDefaultsKey)
        guard stored > 0 else { return defaultRowHeight }
        return min(max(CGFloat(stored), minRowHeight), maxRowHeight)
    }

    private func reloadTree() {
        rebuildTree()
        reloadRows()
    }

    // Filtering hides roots only. A matching parent always owns its complete DLC
    // list, including children that do not match the query.
    private func reloadRows() {
        let selected = Set(outline.selectedRowIndexes.compactMap { rowAppID($0) })
        var expanded = Set(filteredGames.filter { outline.isItemExpanded($0) }.map(\.appID))
        if query.isEmpty {
            expanded = expandedBeforeSearch ?? expanded
            expandedBeforeSearch = nil
            filteredGames = games
        } else {
            if expandedBeforeSearch == nil { expandedBeforeSearch = expanded }
            filteredGames = games.filter { node in
                let childMatches = node.dlc.contains { matches($0.appID) }
                if childMatches { expanded.insert(node.appID) }
                return childMatches || matches(node.appID)
            }
        }

        reloading = true
        outline.reloadData()
        for node in filteredGames where expanded.contains(node.appID) { outline.expandItem(node) }
        let indexes = IndexSet((0..<outline.numberOfRows).filter { row in
            guard let id = rowAppID(row) else { return false }
            return selected.contains(id)
        })
        outline.selectRowIndexes(indexes, byExtendingSelection: false)
        reloading = false
        emptyState.isHidden = !games.isEmpty
        noResults.isHidden = games.isEmpty || !filteredGames.isEmpty
        onChange?()
    }

    private func matches(_ id: Int) -> Bool {
        String(id).contains(query) || displayName(for: id).localizedStandardContains(query)
    }

    // MARK: - public

    func filter(_ text: String) {
        let next = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard query != next else { return }
        query = next
        reloadRows()
    }

    func cachedImage(for id: Int) -> NSImage? { art.cachedImage(for: id) }

    func image(for id: Int) -> NSImage? { art.image(for: id) }

    func selectGame(_ id: Int) {
        for node in filteredGames {
            let row: Int
            if node.appID == id {
                row = outline.row(forItem: node)
            } else if let child = node.dlc.first(where: { $0.appID == id }) {
                outline.expandItem(node)
                row = outline.row(forItem: child)
            } else {
                continue
            }
            guard row >= 0 else { return }
            outline.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
            outline.scrollRowToVisible(row)
            return
        }
    }

    func refresh() {
        reloadTree()
        resolveAll()
    }

    // MARK: - tree model

    // A DLC nests only when its parent is also listed; an orphan stays top-level and
    // removable. List order preserved so the main app stays first.
    private func rebuildTree() {
        var nodeByID: [Int: AppNode] = [:]
        var order: [AppNode] = []

        let included = Set(appIDs)
        func isNestableDLC(_ id: Int) -> Bool {
            guard let parent = store.config.appParents[id], parent != id else { return false }
            return included.contains(parent)
        }
        for id in appIDs where !isNestableDLC(id) {
            let node = AppNode(appID: id)
            nodeByID[id] = node
            order.append(node)
        }
        for id in appIDs where isNestableDLC(id) {
            let parent = store.config.appParents[id]
            if let parent, let node = nodeByID[parent] {
                node.dlc.append(DLCNode(appID: id))
            } else {
                let node = AppNode(appID: id)
                nodeByID[id] = node
                order.append(node)
            }
        }
        games = order
    }

    // MARK: - store resolution

    private func requestRowArt(for appID: Int) -> NSImage? {
        art.requestImage(for: appID, artWidth: Self.decodeWidth) { [weak self] id, image in
            guard let self else { return }
            self.applyToRows(appID: id) { $0.setArt(image) }
            if self.selectedID == id { self.onChange?() }
        }
    }

    private func resolveAll() {
        art.resolveNames(appIDs) { [weak self] id, _ in
            guard let self else { return }
            if self.query.isEmpty {
                self.applyToRows(appID: id) { $0.setName(self.displayName(for: id)) }
                if self.outline.window != nil {
                    _ = self.requestRowArt(for: id)
                }
                if let selected = self.selectedID,
                   selected == id || selected == self.store.config.appParents[id] { self.onChange?() }
            } else {
                self.reloadRows()
            }
            self.onMetadata?(id)
        }
    }

    private func applyToRows(appID: Int, _ apply: (AppRowCell) -> Void) {
        for row in 0..<outline.numberOfRows {
            guard rowAppID(row) == appID,
                  let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? AppRowCell
            else { continue }
            apply(cell)
        }
    }

    private func rowAppID(_ row: Int) -> Int? {
        switch outline.item(atRow: row) {
        case let n as AppNode: return n.appID
        case let d as DLCNode: return d.appID
        default: return nil
        }
    }

    // MARK: - remove

    private func makeContextMenu() -> NSMenu {
        let menu = NSMenu()
        menu.delegate = self
        return menu
    }

    // A base game takes its nested DLC with it; a DLC row goes alone. Selection can mix
    // both. The store owns the change (removeApps drops each app's depot-key group).
    private func removeSelected() {
        remove(ids: outline.selectedRowIndexes.compactMap { rowAppID($0) })
    }

    func removeGame(_ id: Int) { remove(ids: [id]) }

    @discardableResult
    func remove(ids: [Int]) -> Bool {
        let removed = store.config.removalIDs(for: ids)
        let removedList = appIDs.filter { removed.contains($0) }
        guard !removedList.isEmpty else { return false }
        if let gate = confirmRemoval, !gate(removedList) { return false }
        guard performRemoval?(removedList) == true else { return false }
        reloadTree()
        return true
    }

    func removalPrompt(for removed: [Int]) -> (title: String, detail: String) {
        let included = Set(appIDs)
        let titles = removed.filter { id in
            guard let parent = store.config.appParents[id], parent != id else { return true }
            return !included.contains(parent)
        }
        let dlc = removed.count - titles.count
        var parts = [String]()
        if !titles.isEmpty { parts.append(titles.count == 1 ? "1 game" : "\(titles.count) games") }
        if dlc > 0 { parts.append(dlc == 1 ? "1 DLC item" : "\(dlc) DLC items") }
        let summary = parts.joined(separator: " and ")
        let names = titles.isEmpty ? removed : titles
        var examples = names.prefix(3).map { displayName(for: $0) }
        if names.count > examples.count { examples.append("\(names.count - examples.count) more") }
        let preview = ListFormatter.localizedString(byJoining: examples)
        let question = removed.count == 1 ? "Remove \(preview)?" : "Remove \(summary)?"
        let scope = removed.count == 1 ? "" : preview + "\n\n"
        return (question, scope + "This removes the selected items from your macSteam library. Installed files stay on disk.")
    }

    // Clicked row when the right-click is outside the selection, else the whole
    // selection (Finder behavior).
    private func targetRows() -> [Int] {
        let clicked = outline.clickedRow
        let selected = outline.selectedRowIndexes
        if clicked >= 0 && !selected.contains(clicked) { return [clicked] }
        return selected.sorted()
    }

    @objc private func configureAchievements(_ sender: NSMenuItem) {
        onEdit?(sender.tag, .achievements)
    }

    @objc private func configureOnlineFix(_ sender: NSMenuItem) {
        onEdit?(sender.tag, .onlineFix)
    }

    func populateOptions(_ editor: GameEditor, id: Int) {
        let options = store.config.onlineFixGames[id] ?? OnlineFixOptions()
        let labels = ["Enable OnlineFix", "Keep original App ID", "At startup",
                      "Steam Overlay", "Controller input", "Stats"]
        let values = [store.config.onlineFixGames[id] != nil, options.keepRealAppID,
                      options.startupAppID, options.overlayAppID, options.inputAppID, options.statsAppID]
        let controls = zip(labels, values).map { label, value in
            let toggle = GlassSwitch()
            toggle.setAccessibilityLabel(label)
            toggle.state = value ? .on : .off
            return toggle
        }
        let rows = zip(labels, controls).map { SettingRow(title: $0, control: $1) }
        editor.showOptions(rows) { [weak self] in
            self?.saveOptions(id: id, controls: controls)
        }
    }

    private func saveOptions(id: Int, controls: [GlassSwitch]) {
        do {
            try store.mutate { config in
                config.onlineFixGames[id] = controls[0].state == .on ? OnlineFixOptions(
                    keepRealAppID: controls[1].state == .on,
                    startupAppID: controls[2].state == .on,
                    overlayAppID: controls[3].state == .on,
                    inputAppID: controls[4].state == .on,
                    statsAppID: controls[5].state == .on) : nil
            }
        } catch {
            let failure = NSAlert()
            failure.messageText = "Couldn’t save OnlineFix settings"
            failure.informativeText = error.localizedDescription
            failure.runModal()
        }
    }

    @objc private func removeMenuItem(_ sender: NSMenuItem) {
        guard let ids = sender.representedObject as? [Int] else { return }
        remove(ids: ids)
    }

    // MARK: - naming

    // Store name, then persisted lua name, then bare id, so unresolved ids still read.
    func displayName(for appID: Int) -> String {
        if let n = art.name(for: appID) { return n }
        if let n = store.config.appNames[appID], !n.isEmpty { return n }
        return "App \(appID)"
    }

    // DLC count nested under a base game, for the removal confirmation copy.
    func dlcCount(for appID: Int) -> Int {
        games.first { $0.appID == appID }?.dlc.count ?? 0
    }

    // MARK: - NSOutlineView data source

    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        if item == nil { return filteredGames.count }
        if let node = item as? AppNode { return node.dlc.count }
        return 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        if item == nil { return filteredGames[index] }
        let node = item as! AppNode
        return node.dlc[index]
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool {
        if let node = item as? AppNode { return !node.dlc.isEmpty }
        return false
    }

    // MARK: - NSOutlineView delegate

    func outlineViewSelectionDidChange(_ notification: Notification) {
        if !reloading { onChange?() }
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        let artSize = NSSize(width: artWidth, height: artHeight)
        let cell = (outlineView.makeView(withIdentifier: Self.cellID, owner: self) as? AppRowCell)
            ?? AppRowCell(identifier: Self.cellID, artSize: artSize)
        // A recycled cell was built at the previous size; resize so a slider drag
        // doesn't leave stale art dimensions.
        cell.setArtSize(artSize)

        if let node = item as? AppNode {
            cell.configure(name: displayName(for: node.appID), appID: node.appID,
                           art: requestRowArt(for: node.appID), isDLC: false, dlcCount: node.dlc.count)
        } else if let child = item as? DLCNode {
            cell.configure(name: displayName(for: child.appID), appID: child.appID,
                           art: requestRowArt(for: child.appID), isDLC: true)
        }
        cell.actions = { [weak self] in
            guard let id = (item as? AppNode)?.appID ?? (item as? DLCNode)?.appID else { return nil }
            return self?.menu(for: id)
        }
        return cell
    }
}

// MARK: - Context menu

extension AppCardListView: NSMenuDelegate {
    func menu(for id: Int) -> NSMenu {
        let menu = NSMenu()
        let selected = outline.selectedRowIndexes.compactMap { rowAppID($0) }
        populate(menu, ids: selected.contains(id) ? selected : [id])
        return menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        populate(menu, ids: targetRows().compactMap { rowAppID($0) })
    }

    @objc private func browseFixes(_ sender: NSMenuItem) { onFixes?(sender.tag) }
    @objc private func revealDLC(_ sender: NSMenuItem) { onDLC?(sender.tag) }
    @objc private func copyID(_ sender: NSMenuItem) { copyAppID(sender.tag) }
    func copyAppID(_ id: Int) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(String(id), forType: .string)
    }
    @objc private func openStore(_ sender: NSMenuItem) { viewInStore(sender.tag) }
    func viewInStore(_ id: Int) {
        if let url = URL(string: "https://store.steampowered.com/app/\(id)/") {
            NSWorkspace.shared.open(url)
        }
    }

    private func populate(_ menu: NSMenu, ids: [Int]) {
        guard let first = ids.first else { return }
        if ids.count == 1 {
            func add(_ title: String, _ symbol: String, _ action: Selector) {
                let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
                item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
                item.target = self
                item.tag = first
            }
            if let node = games.first(where: { $0.appID == first }) {
                if (1...0xffffff).contains(first), first != 480 {
                    add("Achievements…", "trophy", #selector(configureAchievements(_:)))
                    add("OnlineFix…", "network", #selector(configureOnlineFix(_:)))
                }
                add("Game Fixes…", "cross.case", #selector(browseFixes(_:)))
                if !node.dlc.isEmpty {
                    let submenu = NSMenu()
                    for dlc in node.dlc {
                        let item = submenu.addItem(withTitle: displayName(for: dlc.appID),
                                                   action: #selector(revealDLC(_:)), keyEquivalent: "")
                        item.target = self
                        item.tag = dlc.appID
                    }
                    let parent = menu.addItem(withTitle: "Downloadable Content", action: nil, keyEquivalent: "")
                    parent.image = NSImage(systemSymbolName: "shippingbox", accessibilityDescription: nil)
                    parent.submenu = submenu
                }
                menu.addItem(.separator())
            }
            add("Copy App ID", "doc.on.doc", #selector(copyID(_:)))
            add("View in Store", "bag", #selector(openStore(_:)))
            menu.addItem(.separator())
        }

        let title: String
        if ids.count == 1 {
            let count = dlcCount(for: first)
            title = "Remove \(displayName(for: first))" + (count > 0 ? " and \(count) DLC" : "")
        } else {
            title = "Remove \(ids.count) Items"
        }
        let item = NSMenuItem(title: title, action: #selector(removeMenuItem(_:)), keyEquivalent: "")
        item.target = self
        item.image = NSImage(systemSymbolName: "trash", accessibilityDescription: nil)
        item.representedObject = ids
        menu.addItem(item)
    }
}

// NSOutlineView beeps on Delete; this turns it into a removal.
@MainActor
final class DeletingOutlineView: NSOutlineView {
    var onDeleteKey: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if deleteKeyCodes.contains(event.keyCode) { onDeleteKey?(); return }
        super.keyDown(with: event)
    }

    // File > Remove (Cmd-Delete) routes here via the responder chain (target=nil).
    @objc func removeApps(_ sender: Any?) {
        onDeleteKey?()
    }

    // Grey out when nothing is selected. NSMenuValidation is informal, so not an override.
    @objc func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(removeApps(_:)) {
            return selectedRow >= 0
        }
        return true
    }
}

@MainActor
final class AppRowCell: NSTableCellView {
    private let art = NSImageView()
    private let placeholder = NSImageView()
    private let nameLabel = NSTextField(labelWithString: "")
    private let detailLabel = NSTextField(labelWithString: "")

    var actions: (() -> NSMenu?)?
    private lazy var more = GlassButton(image: NSImage(systemSymbolName: "ellipsis", accessibilityDescription: "Game Actions")!,
                                     target: self, action: #selector(showMenu))

    @objc private func showMenu() {
        actions?()?.popUp(positioning: nil, at: NSPoint(x: 0, y: more.bounds.minY), in: more)
    }

    // Held so the row can be resized (via the size slider) after construction.
    private var artWidthConstraint: NSLayoutConstraint!
    private var artHeightConstraint: NSLayoutConstraint!

    init(identifier: NSUserInterfaceItemIdentifier, artSize: NSSize) {
        super.init(frame: .zero)
        self.identifier = identifier
        build(artSize: artSize)
    }
    required init?(coder: NSCoder) { fatalError() }

    private func build(artSize: NSSize) {
        art.imageScaling = .scaleProportionallyUpOrDown
        art.wantsLayer = true
        art.layer?.cornerRadius = 6
        art.layer?.masksToBounds = true
        art.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
        art.translatesAutoresizingMaskIntoConstraints = false

        placeholder.image = NSImage(systemSymbolName: "photo", accessibilityDescription: nil)
        placeholder.symbolConfiguration = .init(pointSize: 22, weight: .regular)
        placeholder.contentTintColor = Colors.quiet
        placeholder.translatesAutoresizingMaskIntoConstraints = false

        nameLabel.font = .systemFont(ofSize: 14, weight: .semibold)
        nameLabel.textColor = .labelColor
        nameLabel.lineBreakMode = .byTruncatingTail
        detailLabel.font = .systemFont(ofSize: 12)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.lineBreakMode = .byTruncatingTail
        for label in [nameLabel, detailLabel] {
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        let labels = NSStackView(views: [nameLabel, detailLabel])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 2
        labels.translatesAutoresizingMaskIntoConstraints = false

        addSubview(art)
        addSubview(placeholder)
        addSubview(labels)
        more.symbolName = "ellipsis"
        more.isBordered = false
        more.translatesAutoresizingMaskIntoConstraints = false
        addSubview(more)

        artWidthConstraint = art.widthAnchor.constraint(equalToConstant: artSize.width)
        artHeightConstraint = art.heightAnchor.constraint(equalToConstant: artSize.height)
        artWidthConstraint.priority = .init(999)
        artHeightConstraint.priority = .init(999)
        art.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        art.setContentCompressionResistancePriority(.defaultLow, for: .vertical)

        NSLayoutConstraint.activate([
            art.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            art.centerYAnchor.constraint(equalTo: centerYAnchor),
            artWidthConstraint,
            artHeightConstraint,

            placeholder.centerXAnchor.constraint(equalTo: art.centerXAnchor),
            placeholder.centerYAnchor.constraint(equalTo: art.centerYAnchor),

            art.heightAnchor.constraint(lessThanOrEqualTo: heightAnchor, constant: -8),
            art.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, multiplier: 0.48),
            art.heightAnchor.constraint(equalTo: art.widthAnchor, multiplier: 215.0 / 460.0),
            labels.leadingAnchor.constraint(equalTo: art.trailingAnchor, constant: 12),
            labels.centerYAnchor.constraint(equalTo: centerYAnchor),
            labels.trailingAnchor.constraint(equalTo: more.leadingAnchor, constant: -8),
            more.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            more.centerYAnchor.constraint(equalTo: centerYAnchor),
            more.widthAnchor.constraint(equalToConstant: 28),
            more.heightAnchor.constraint(equalToConstant: 26),
        ])
    }

    func setArtSize(_ size: NSSize) {
        guard artWidthConstraint.constant != size.width
            || artHeightConstraint.constant != size.height else { return }
        artWidthConstraint.constant = size.width
        artHeightConstraint.constant = size.height
    }

    func configure(name: String, appID: Int, art image: NSImage?, isDLC: Bool, dlcCount: Int = 0) {
        nameLabel.stringValue = name.isEmpty ? "App \(appID)" : name
        nameLabel.font = .systemFont(ofSize: 14, weight: isDLC ? .regular : .semibold)

        let suffix = isDLC ? "DLC" : "\(dlcCount) DLC"
        detailLabel.stringValue = "App ID \(appID)  ·  \(suffix)"
        setArt(image)
    }

    func setName(_ name: String) {
        if !name.isEmpty { nameLabel.stringValue = name }
    }

    func setArt(_ image: NSImage?) {
        art.image = image
        placeholder.isHidden = (image != nil)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        art.image = nil
        placeholder.isHidden = false
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance { [weak self] in
            self?.art.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
        }
    }
}
