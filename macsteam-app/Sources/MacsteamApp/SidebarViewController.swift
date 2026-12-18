// The source-list sidebar. Its selection drives the detail pane.

import AppKit
import Combine

final class SidebarViewController: NSViewController {
    private let onSelect: (MainViewController.Item) -> Void
    private var updateSubscription: AnyCancellable?
    private var outline: NSOutlineView!

    var showingArtwork = false {
        didSet { if oldValue != showingArtwork, isViewLoaded { updateSelection() } }
    }
    private let count = NSTextField(labelWithString: "")
    var appCount = 0 {
        didSet { count.stringValue = String(appCount) }
    }

    private var leafRowHeight: CGFloat {
        max(32, ceil(Typography.body.ascender - Typography.body.descender) + 12)
    }
    private var groupRowHeight: CGFloat {
        max(22, ceil(Typography.columnHeader.ascender - Typography.columnHeader.descender) + 8)
    }

    private enum Row {
        case group(String)
        case leaf(title: String, symbol: String, item: MainViewController.Item)
    }

    private let rows: [Row] = [
        .group("Library"),
        .leaf(title: "Apps", symbol: ConfigViewController.Section.apps.symbol,
              item: .config(.apps)),
        .group("macSteam"),
        .leaf(title: "Steam", symbol: "wrench.and.screwdriver", item: .steam),
        .leaf(title: "Settings", symbol: ConfigViewController.Section.settings.symbol,
              item: .config(.settings)),
    ]

    init(onSelect: @escaping (MainViewController.Item) -> Void) {
        self.onSelect = onSelect
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let scroll = makeScrollView()

        outline = NSOutlineView()
        outline.headerView = nil
        outline.rowSizeStyle = .medium
        outline.floatsGroupRows = false
        outline.style = .sourceList
        outline.selectionHighlightStyle = .none
        outline.intercellSpacing = NSSize(width: 0, height: 2)
        count.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        count.alignment = .right
        count.translatesAutoresizingMaskIntoConstraints = false
        count.setContentHuggingPriority(.required, for: .horizontal)
        count.setContentCompressionResistancePriority(.required, for: .horizontal)
        outline.backgroundColor = .clear

        let col = NSTableColumn(identifier: .init("main"))
        col.resizingMask = .autoresizingMask
        outline.addTableColumn(col)
        outline.outlineTableColumn = col
        outline.columnAutoresizingStyle = .uniformColumnAutoresizingStyle

        outline.dataSource = self
        outline.delegate = self
        scroll.documentView = outline

        let root = NSView()
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.automaticallyAdjustsContentInsets = false
        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.imageScaling = .scaleProportionallyUpOrDown
        let version = UpdaterManager.shared.currentVersion
        let brand = NSTextField(labelWithString: "macSteam")
        brand.font = .systemFont(ofSize: 13, weight: .semibold)
        let value = NSTextField(labelWithString: version)
        value.font = .systemFont(ofSize: 11)
        value.textColor = .secondaryLabelColor
        let labels = NSStackView(views: [brand, value])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 2
        let update = NSButton(image: NSImage(systemSymbolName: "arrow.triangle.2.circlepath",
                                            accessibilityDescription: nil)!,
                              target: self, action: #selector(checkForUpdates))
        update.isBordered = false
        update.contentTintColor = .secondaryLabelColor
        updateSubscription = UpdaterManager.shared.$canCheckForUpdates.sink { [weak update] ready in
            update?.isEnabled = ready
            let label = ready ? "Check for macSteam Updates…" : "macSteam update in progress"
            update?.toolTip = label
            update?.setAccessibilityLabel(label)
        }
        let footer = NSStackView(views: [icon, labels, NSView(), update])
        footer.alignment = .centerY
        footer.translatesAutoresizingMaskIntoConstraints = false
        let divider = NSBox()
        divider.boxType = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false
        [scroll, footer, divider].forEach { root.addSubview($0) }
        NSLayoutConstraint.activate([
            scroll.topAnchor.constraint(equalTo: root.safeAreaLayoutGuide.topAnchor, constant: 5),
            scroll.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: divider.topAnchor, constant: -8),
            divider.heightAnchor.constraint(equalToConstant: 1),
            divider.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            divider.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            divider.bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -12),
            icon.widthAnchor.constraint(equalToConstant: 38),
            icon.heightAnchor.constraint(equalToConstant: 38),
            update.widthAnchor.constraint(equalToConstant: 28),
            update.heightAnchor.constraint(equalToConstant: 28),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -16),
            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 16),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16)
        ])
        view = root
        outline.reloadData()
    }

    @objc private func checkForUpdates() {
        UpdaterManager.shared.checkForUpdates()
    }

    private func updateSelection() {
        for row in 0..<outline.numberOfRows {
            guard let cell = outline.view(atColumn: 0, row: row, makeIfNecessary: false) as? NavigationCell else { continue }
            let background = outline.rowView(atRow: row, makeIfNecessary: false) as? NavigationRow
            background?.needsDisplay = true
            cell.update(selected: row == outline.selectedRow, onArtwork: showingArtwork)
            if count.superview === cell {
                count.textColor = row == outline.selectedRow ? SidebarSelection.ink : .secondaryLabelColor
            }
        }
        outline.needsDisplay = true
    }

    func select(_ item: MainViewController.Item) {
        for (i, row) in rows.enumerated() {
            if case .leaf(_, _, let it) = row, it == item {
                let outlineRow = outline.row(forItem: i)
                guard outlineRow >= 0 else { return }
                outline.selectRowIndexes(IndexSet(integer: outlineRow), byExtendingSelection: false)
                outline.scrollRowToVisible(outlineRow)
                return
            }
        }
    }
}

// MARK: - Source list data source / delegate

extension SidebarViewController: NSOutlineViewDataSource, NSOutlineViewDelegate {
    func outlineView(_ outlineView: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        item == nil ? rows.count : 0
    }

    func outlineView(_ outlineView: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        index
    }

    func outlineView(_ outlineView: NSOutlineView, isItemExpandable item: Any) -> Bool { false }

    func outlineView(_ outlineView: NSOutlineView, isGroupItem item: Any) -> Bool {
        guard let i = item as? Int, case .group = rows[i] else { return false }
        return true
    }

    func outlineView(_ outlineView: NSOutlineView, shouldSelectItem item: Any) -> Bool {
        guard let i = item as? Int else { return false }
        if case .group = rows[i] { return false }
        return true
    }

    func outlineView(_ outlineView: NSOutlineView, viewFor tableColumn: NSTableColumn?, item: Any) -> NSView? {
        guard let i = item as? Int else { return nil }
        switch rows[i] {
        case .group(let title):
            let cell = NSTableCellView()
            let label = NSTextField(labelWithString: title)
            label.font = .systemFont(ofSize: 11.5, weight: .semibold)
            label.textColor = .secondaryLabelColor
            label.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(label)
            NSLayoutConstraint.activate([
                label.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
                label.bottomAnchor.constraint(equalTo: cell.bottomAnchor, constant: -2),
            ])
            return cell

        case .leaf(let title, let symbol, let destination):
            let cell = NavigationCell()
            let img = cell.icon
            img.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            img.symbolConfiguration = .init(pointSize: 14, weight: .regular)
            img.translatesAutoresizingMaskIntoConstraints = false
            let label = cell.title
            label.stringValue = title
            label.lineBreakMode = .byTruncatingTail
            label.translatesAutoresizingMaskIntoConstraints = false
            cell.addSubview(img)
            cell.addSubview(label)
            let selected = outlineView.row(forItem: item) == outlineView.selectedRow
            cell.update(selected: selected, onArtwork: showingArtwork)
            let showCount = destination == .config(.apps)
            if showCount {
                cell.addSubview(count)
                count.textColor = selected ? SidebarSelection.ink : .secondaryLabelColor
                count.centerYAnchor.constraint(equalTo: cell.centerYAnchor).isActive = true
                count.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -12).isActive = true
            }
            NSLayoutConstraint.activate([
                img.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 6),
                img.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                img.widthAnchor.constraint(equalToConstant: 20),
                label.leadingAnchor.constraint(equalTo: img.trailingAnchor, constant: 6),
                label.trailingAnchor.constraint(equalTo: showCount ? count.leadingAnchor : cell.trailingAnchor, constant: -6),
                label.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
            return cell
        }
    }

    func outlineView(_ outlineView: NSOutlineView, heightOfRowByItem item: Any) -> CGFloat {
        guard let i = item as? Int, case .group = rows[i] else {
            return leafRowHeight
        }
        return groupRowHeight + (i == 0 ? 0 : 12)
    }

    func outlineView(_ outlineView: NSOutlineView, rowViewForItem item: Any) -> NSTableRowView? {
        let row = NavigationRow()
        return row
    }

    func outlineViewSelectionDidChange(_ notification: Notification) {
        let sel = outline.selectedRow
        guard sel >= 0, let i = outline.item(atRow: sel) as? Int else { return }
        if case .leaf(_, _, let item) = rows[i] {
            updateSelection()
            onSelect(item)
        }
    }
}

// Opaque pairs keep the selected row legible over changing cover art.
private enum SidebarSelection {
    static let ink = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.52, green: 0.77, blue: 1, alpha: 1)
            : NSColor(srgbRed: 0.02, green: 0.32, blue: 0.72, alpha: 1)
    }
    static let fill = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.10, green: 0.20, blue: 0.34, alpha: 1)
            : NSColor(srgbRed: 0.85, green: 0.90, blue: 0.99, alpha: 1)
    }
}

private final class NavigationCell: NSView {
    let title = NSTextField(labelWithString: "")
    let icon = NSImageView()

    func update(selected: Bool, onArtwork: Bool) {
        icon.contentTintColor = selected ? SidebarSelection.ink : (onArtwork ? .labelColor : .systemBlue)
        title.font = .systemFont(ofSize: 14, weight: selected ? .semibold : .regular)
        title.textColor = selected ? SidebarSelection.ink : .labelColor
    }
}

private final class NavigationRow: NSTableRowView {
    override var isSelected: Bool { didSet { needsDisplay = true } }
    override var interiorBackgroundStyle: NSView.BackgroundStyle { .normal }
    override func drawBackground(in dirtyRect: NSRect) {
        guard isSelected else { return }
        let radius = bounds.height / 2
        SidebarSelection.fill.setFill()
        NSBezierPath(roundedRect: bounds.insetBy(dx: 10, dy: 0), xRadius: radius, yRadius: radius).fill()
    }
}
