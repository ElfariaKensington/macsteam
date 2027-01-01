import AppKit
import CloudRedirectKit

extension CloudSavesViewController {
    func number(_ row: Row, _ key: String) -> Int {
        (row[key] as? NSNumber)?.intValue ?? Int(row[key] as? String ?? "") ?? 0
    }

    func quantity(_ count: Int, _ unit: String) -> String { "\(count) \(unit)" + (count == 1 ? "" : "s") }

    func title(for row: Row) -> String {
        let name = row["name"] as? String ?? ""
        return name.isEmpty || name == "Unknown game" ? "App \(number(row, "appId"))" : name
    }

    func paged(_ rows: [Row]) -> [Row] {
        if listOffset >= rows.count { listOffset = max(0, (rows.count - 1) / 8 * 8) }
        return Array(rows.dropFirst(listOffset).prefix(8))
    }

    func pagination(_ count: Int) {
        guard count > 8 else { return }
        let previous = button("Previous", id: "previous", enabled: listOffset > 0) {
            $0.listOffset = max(0, $0.listOffset - 8)
            $0.render(scrollTo: 0)
        }
        let next = button("Next", id: "next", enabled: listOffset + 8 < count) {
            $0.listOffset += 8
            $0.render(scrollTo: 0)
        }
        let line = NSStackView(views: [previous, label("\(listOffset + 1)–\(min(count, listOffset + 8)) of \(count)"), next])
        line.spacing = 10
        addFullWidth(line)
    }

    func refreshSaves(restoring y: CGFloat? = nil) {
        problemFiles = nil
        run("Reading saved games…", cancellable: true, restoring: y) { owner in
            await owner.backend.readBackups()
            try Task.checkCancellation()
            try await owner.backend.loadGames()
        }
    }

    func saves() {
        let rows = gameRows.filter {
            searchText.isEmpty || title(for: $0).localizedCaseInsensitiveContains(searchText)
                || String(number($0, "appId")).contains(searchText)
        }
        let search = GlassSearchField(frame: .zero)
        search.placeholderString = "Search by name or app ID"
        search.stringValue = searchText
        search.field.target = self
        search.field.action = #selector(searchGames(_:))
        search.field.setAccessibilityLabel("Search saved games")
        (search.field.cell as? NSSearchFieldCell)?.sendsWholeSearchString = true
        let line = NSStackView(views: [search, button("Refresh", id: "refreshLibrary") { $0.refreshSaves() }])
        line.spacing = 8
        addFullWidth(line)
        var games = paged(rows).map { app in
            let id = number(app, "appId")
            let local = app["isLocal"] as? Bool == true
            let remote = app["isRemote"] as? Bool == true
            let location = local && remote ? "This Mac and cloud" : local ? "This Mac" : "Cloud only"
            let detail = local ? "\(location) · \(quantity(number(app, "fileCount"), "file")) · \(app["sizeFormatted"] as? String ?? "")" : location
            let actions = gameActions(id: id, name: title(for: app), local: local, remote: remote)
            let row = SettingRow(title: title(for: app), subtitle: detail, control: actions)
            row.identifier = .init("cloud.game.\(id)")
            row.toolTip = "App \(id)"
            return row
        }
        if games.isEmpty {
            let message = backend.text("accountId").isEmpty ? "Sign in to Steam, then refresh." :
                searchText.isEmpty ? "No saved games found." : "No matching games found."
            games = [SettingRow(title: message, control: label(""))]
        }
        group(rows.isEmpty ? "Saved games" : "Saved games · \(quantity(rows.count, "game"))", games)
        pagination(rows.count)
        backupsSection()
        group("Maintenance", [
            SettingRow(title: "Steam Community files", subtitle: "Files held by Steam for app 760.",
                control: button("Files…", id: "community") { $0.openTool(.files(760, "")) }),
            SettingRow(title: "Unreferenced files", subtitle: "Look for local files missing from the game inventory.",
                       control: button("Scan", id: "orphans", enabled: !backend.text("accountId").isEmpty) { owner in
                owner.run("Scanning saves…") {
                    $0.problemFiles = await $0.backend.scanUnreferencedFiles()
                    if $0.problemFiles?.isEmpty == true { $0.notice("No unreferenced files found.") }
                }
            })
        ])
        if let problems = problemFiles, !problems.isEmpty {
            group("Unreferenced files", problems.prefix(8).map {
                SettingRow(title: title(for: $0), subtitle: "\(quantity(number($0, "orphanCount"), "file"))",
                           control: label($0["orphanSizeFormatted"] as? String ?? ""))
            })
        }
    }

    @objc private func searchGames(_ field: NSSearchField) {
        guard !busy, searchText != field.stringValue else { return }
        searchText = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        listOffset = 0
        render(scrollTo: 0)
    }

    private func gameActions(id: Int, name: String, local: Bool, remote: Bool) -> NSStackView {
        var actions: [NSButton] = []
        if local {
            let backup = button("Back Up", id: "backup.\(id)") { owner in
                owner.run("Backing up \(name)…") {
                    try await $0.backend.createBackup(id)
                    await $0.backend.readBackups()
                    $0.notice("Saved a backup of \(name).")
                }
            }
            backup.toolTip = "Back up local files and Steam userdata. Close the game first."
            backup.setAccessibilityLabel("Back up \(name)")
            actions.append(backup)
        }
        if remote {
            let files = button("Files…", id: "files.\(id)") { $0.openTool(.files(id, name)) }
            files.setAccessibilityLabel("Cloud files for \(name)")
            actions.append(files)
        }
        let more = GlassButton()
        more.title = ""
        more.image = NSImage(systemSymbolName: "ellipsis", accessibilityDescription: nil)
        more.imagePosition = .imageOnly
        more.symbolName = "ellipsis"
        more.toolTip = "More actions for \(name)"
        more.setAccessibilityLabel(more.toolTip)
        bind(more, "more.\(id)") { owner, sender in
            let menu = owner.gameMenu(id: id, local: local)
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: -3), in: sender)
        }
        actions.append(more)
        let controls = NSStackView(views: actions)
        controls.spacing = 6
        return controls
    }

    func gameMenu(id: Int, local: Bool) -> NSMenu {
        let menu = NSMenu()
        func add(_ label: String, _ symbol: String, _ action: Selector) {
            let item = menu.addItem(withTitle: label, action: action, keyEquivalent: "")
            item.tag = id
            item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
            item.target = self
        }
        if local {
            add("Show in Finder", "folder", #selector(showGameFolder(_:)))
            menu.addItem(.separator())
        }
        add("Delete Saves…", "trash", #selector(removeGame(_:)))
        return menu
    }

    @objc private func showGameFolder(_ sender: NSMenuItem) {
        guard !busy, sender.tag > 0 else { return }
        NSWorkspace.shared.open(backend.saveDirectory.appendingPathComponent(String(sender.tag)))
    }

    @objc private func removeGame(_ sender: NSMenuItem) {
        let id = sender.tag
        guard !busy, id > 0, let row = backend.games.first(where: { number($0, "appId") == id }) else { return }
        let name = title(for: row)
        let remote = row["isRemote"] as? Bool == true
        let scope = remote ? "local files, Steam userdata and cloud saves" : "local files and Steam userdata"
        confirm("Delete saves for \(name)?",
                message: "This removes \(scope) for app \(id). A backup can recover local files only. Quit the game and Steam first.",
                action: "Delete Saves", destructive: true) { owner in
            owner.run("Removing saved data…") {
                try await $0.backend.removeGameData(id)
                $0.notice("Removed saves for \(name).")
            }
        }
    }

    private func backupsSection() {
        let rows = backend.backups
        if rows.isEmpty {
            group("Local backups", [
                SettingRow(title: "No local backups yet",
                           subtitle: "Use Back Up next to a game above to save a local copy.",
                           control: label(""))
            ])
            return
        }
        if backupOffset >= rows.count { backupOffset = max(0, (rows.count - 1) / 8 * 8) }
        let page = Array(rows.dropFirst(backupOffset).prefix(8))
        let dateParser = ISO8601DateFormatter()
        let items = page.enumerated().map { index, row in
            let id = number(row, "appId")
            let path = row["path"] as? String ?? ""
            let name = backend.backupNames[id].map { $0 == "Unknown game" ? "App \(id)" : $0 } ?? "App \(id)"
            let date = dateParser.date(from: row["timestamp"] as? String ?? "")?.formatted(date: .abbreviated, time: .shortened) ?? "Unknown date"
            let detail = "\(date) · \(quantity(number(row, "fileCount"), "file")) · \(row["sizeFormatted"] as? String ?? "")"
            let restore = button("Restore…", id: "restore.\(index)", enabled: id > 0) {
                $0.confirm("Restore \(name)?", message: "Replace matching local files with the copy from \(date). Quit the game and Steam first.", action: "Restore", destructive: true) { owner in
                    owner.run("Restoring files…") { controller in
                        let message = try await controller.backend.restore(path)
                        controller.notice(message)
                    }
                }
            }
            let remove = button("Delete…", id: "removeBackup.\(index)") {
                $0.confirm("Delete this backup?", message: "Permanently delete the copy of \(name) from \(date). Current game files will be kept.", action: "Delete", destructive: true) { owner in
                    owner.run("Removing backup…") { try await $0.backend.removeBackup(path) }
                }
            }
            let controls = NSStackView(views: [restore, remove])
            controls.spacing = 6
            return SettingRow(title: name, subtitle: detail, control: controls)
        }
        group("Local backups · \(rows.count) saved \(rows.count == 1 ? "copy" : "copies")", items)
        if rows.count > 8 {
            let previous = button("Previous", id: "previousBackups", enabled: backupOffset > 0) {
                $0.backupOffset = max(0, $0.backupOffset - 8)
                $0.render()
            }
            let next = button("Next", id: "nextBackups", enabled: backupOffset + 8 < rows.count) {
                $0.backupOffset += 8
                $0.render()
            }
            let line = NSStackView(views: [previous, label("\(backupOffset + 1)–\(min(rows.count, backupOffset + 8)) of \(rows.count)"), next])
            line.spacing = 10
            addFullWidth(line)
        }
    }

    func readFiles(_ id: Int) {
        currentSelection.removeAll()
        listOffset = 0
        run("Reading cloud files…", cancellable: true) { try await $0.backend.refreshFiles(appID: id) }
    }

    func files(_ id: Int) {
        let matches = backend.cloudAppID == id && backend.cloudCommunity == (id == 760)
        let list = (matches ? backend.cloudFiles : []).sorted {
            ($0["name"] as? String ?? "").localizedStandardCompare($1["name"] as? String ?? "") == .orderedAscending
        }
        let available = Set(list.compactMap { $0["name"] as? String })
        currentSelection.formIntersection(available)
        let remove = button("Delete…", id: "deleteFiles", enabled: !currentSelection.isEmpty) { owner in
            let names = owner.currentSelection.sorted()
            let summary = names.prefix(4).joined(separator: "\n") + (names.count > 4 ? "\n…" : "")
            owner.confirm("Delete \(owner.quantity(names.count, "file")) from the cloud?", message: "This changes cloud data for app \(id). Close the game on all devices first.\n\n\(summary)", action: "Delete", destructive: true) {
                $0.run("Deleting selected files…") { controller in
                    defer { controller.currentSelection.removeAll() }
                    try await controller.backend.refreshFiles(appID: id, removing: names)
                }
            }
        }
        let refresh = button("Refresh", id: "refreshFiles") { $0.readFiles(id) }
        let count = list.isEmpty && !feedback.isEmpty ? "Files unavailable" : quantity(list.count, "file")
        let selection = label("\(count) · \(currentSelection.count) selected")
        selection.font = Typography.sectionHeader
        selection.textColor = .labelColor
        selection.setContentHuggingPriority(.defaultLow, for: .horizontal)
        let controls = NSStackView(views: [selection, refresh, remove])
        controls.spacing = 8
        controls.distribution = .fill
        controls.alignment = .centerY
        addFullWidth(controls)
        let rows = paged(list).enumerated().map { index, file in
            let name = file["name"] as? String ?? ""
            let size = ByteCountFormatter.string(fromByteCount: Int64(number(file, "size")), countStyle: .file)
            let check = GlassButton(checkboxWithTitle: "", target: nil, action: nil)
            check.glassKind = 4
            check.state = currentSelection.contains(name) ? .on : .off
            check.isEnabled = !name.isEmpty
            check.setAccessibilityLabel("Select \(name)")
            check.setAccessibilityHelp(size)
            bind(check, "file.\(index)") { owner, sender in
                if (sender as? NSButton)?.state == .on { owner.currentSelection.insert(name) }
                else { owner.currentSelection.remove(name) }
                selection.stringValue = "\(count) · \(owner.currentSelection.count) selected"
                remove.isEnabled = !owner.currentSelection.isEmpty
            }
            let controls = NSStackView(views: [label(size), check])
            controls.spacing = 12
            return SettingRow(title: name, control: controls)
        }
        group(id == 760 ? "Steam" : providerName(backend.currentProvider), rows)
        pagination(list.count)
    }
}
