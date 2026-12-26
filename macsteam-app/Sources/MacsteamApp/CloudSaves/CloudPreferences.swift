import AppKit
import CloudRedirectKit

extension CloudSavesViewController {
    static let locations = [
        ("local", "This Mac"), ("folder", "Folder"), ("gdrive", "Google Drive"),
        ("onedrive", "OneDrive"), ("r2", "Cloudflare R2"), ("s3", "S3")
    ]

    func overview() {
        let name = backend.text("accountName")
        let account = name.isEmpty ? "Managed games" : "Managed games for \(name)"
        let provider = backend.currentProvider
        let needsRuntime = backend.deploy["slssteamInstalled"] as? Bool == true &&
            (backend.deploy["alreadyDeployed"] as? Bool != true || backend.deploy["needsRepair"] as? Bool == true ||
             backend.deploy["updateAvailable"] as? Bool == true)
        var storage = [
            toggle("Redirect cloud saves", "\(account). Restart Steam after changing this setting.",
                   id: "redirect", value: backend.isRedirecting) { owner, enabled in
                owner.run("Saving…") { try await $0.backend.setRedirect(enabled, appIDs: $0.backend.selectedAppIDs) }
            },
            SettingRow(title: "Save location", control: picker(Self.locations, selected: provider, id: "location") {
                $0.selectProvider($1)
            })
        ]
        if provider == "folder" {
            let path = backend.text("syncFolderPath")
            let folder = path.isEmpty ? "Choose a folder" : (path as NSString).abbreviatingWithTildeInPath
            storage.append(SettingRow(title: "Sync folder", subtitle: folder, control:
                button("Choose…", id: "folder", prominent: !needsRuntime && path.isEmpty) { $0.chooseFolder() }))
        } else if provider != "local" {
            let open = connectionProvider == provider
            let subtitle = ["s3", "r2"].contains(provider) ? "Credentials and connection test" : "Account and connection test"
            storage.append(SettingRow(title: providerName(provider), subtitle: subtitle,
                control: button(open ? "Hide" : "Manage", id: "provider", prominent: !open && !needsRuntime) { owner in
                    if open { owner.resetConnection(); owner.render() }
                    else { owner.openProvider() }
                }))
        }
        group("Storage", storage)
        if connectionProvider == provider { providerSettings() }
        group("Steam", runtimeRows())
        group("Transfers", [
            SettingRow(title: "Copy cloud saves", subtitle: "Transfer data between two cloud providers.",
                control: button("Transfer…", id: "transfer") { $0.openTool(.transfer) })
        ])
    }

    private func runtimeRows() -> [SettingRow] {
        let state = backend.deploy
        let installed = state["alreadyDeployed"] as? Bool == true
        let repair = state["needsRepair"] as? Bool == true
        let update = state["updateAvailable"] as? Bool == true
        let hasSteam = state["slssteamInstalled"] as? Bool == true
        let text = state["statusMessage"] as? String ?? ""
        var title = "CloudRedirect"
        var description = text.isEmpty ? "Installed and up to date." : text
        var controls: [NSView] = []
        if !hasSteam {
            description = "Steam could not be found in Applications."
        } else if repair {
            title = "CloudRedirect needs repair"
            description = "The installed files and Steam configuration differ."
        } else if !installed {
            title = "Install CloudRedirect"
            description = "Quit Steam before installing the cloud save service."
        } else if update {
            description = "A runtime update is available."
        }
        if !installed || update || repair {
            let action = repair ? "Repair" : installed ? "Update" : "Install"
            controls.append(button(action + "…", id: "install", enabled: hasSteam, prominent: connectionProvider == nil) { owner in
                owner.confirm("\(action) CloudRedirect?", message: "This changes the Steam app in Applications. Quit Steam first. Your save files and cloud settings are kept.", action: action) {
                    $0.changeRuntime(installed ? "update" : "deploy")
                }
            })
        }
        if installed {
            controls.append(button("Remove…", id: "remove") { owner in
                owner.confirm("Remove CloudRedirect from Steam?", message: "Quit Steam first. Your saves, backups and provider settings will be kept.",
                              action: "Remove", destructive: true) { $0.changeRuntime("undeploy") }
            })
        }
        let buttons = NSStackView(views: controls)
        buttons.spacing = 6
        var rows = [SettingRow(title: title, subtitle: description, control: buttons)]
        if installed || !hasSteam {
            let current = (repair || update) && !text.isEmpty ? text : "Check the current Steam session."
            rows.append(SettingRow(title: "Runtime status", subtitle: current,
                                   control: button("Refresh", id: "reload") { $0.reloadPreferences() }))
        }
        return rows
    }

    private func changeRuntime(_ method: String, confirmed: Bool = false) {
        run("Updating the Steam integration…") { owner in
            if let warning = try await owner.backend.runtimeAction(method, confirmed: confirmed) {
                owner.confirm("Steam compatibility could not be verified",
                              message: warning + "\n\nContinue with this installation?", action: "Continue", destructive: true) {
                    $0.changeRuntime(method, confirmed: true)
                }
            } else {
                owner.notice(method == "undeploy" ? "CloudRedirect was removed from Steam." : "CloudRedirect is installed. Start Steam to activate it.")
            }
        }
    }

    func syncSettings() {
        let field = textField(idsDraft ?? backend.selectedAppIDs, placeholder: "620, 730", id: "ids")
        idsField = field
        let save = button("Save", id: "saveIDs", prominent: true) { owner in
            let text = owner.idsField?.stringValue ?? ""
            owner.idsDraft = text
            owner.run("Saving game IDs…") { controller in
                try await controller.backend.setRedirect(controller.backend.isRedirecting, appIDs: text)
                controller.idsDraft = nil
                controller.notice("Saved. Restart Steam to apply the changes.")
            }
        }
        let controls = NSStackView(views: [field, save])
        controls.spacing = 7
        group("Managed games", [
            SettingRow(title: "Additional app IDs", subtitle: "Separate IDs with commas.",
                       control: controls),
            setting("Show notifications", "Notify when the runtime loads in Steam.", "notificationsEnabled")
        ])
        let active = backend.bool("statsSyncEnabled")
        group("Game activity", [
            setting("Sync game activity", "Activity sync is experimental. Keep a local backup.", "statsSyncEnabled"),
            setting("Achievements", nil, "syncAchievements", enabled: active),
            setting("Playtime", nil, "syncPlaytime", enabled: active)
        ])
        group("Scripts", [setting("Sync Lua scripts", "Merge scripts with the cloud archive. Existing scripts are kept.", "syncLuas")])
    }

    private func setting(_ title: String, _ subtitle: String?, _ key: String, enabled: Bool = true) -> SettingRow {
        toggle(title, subtitle, id: key, value: backend.bool(key), enabled: enabled) { owner, state in
            owner.run("Saving…") { controller in
                try await controller.backend.updateSetting(key, value: state)
            }
        }
    }

    func textField(_ value: String, placeholder: String, id: String, secret: Bool = false) -> NSTextField {
        let field = secret ? NSSecureTextField() : NSTextField()
        field.identifier = .init("cloud." + id)
        field.stringValue = value
        field.placeholderString = placeholder
        field.bezelStyle = .roundedBezel
        field.font = Typography.body
        field.lineBreakMode = .byTruncatingMiddle
        field.widthAnchor.constraint(equalToConstant: secret || id != "ids" ? 210 : 150).isActive = true
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func readPins() {
        run("Reading game scripts…", cancellable: true) { owner in
            await owner.backend.refreshPins()
            try Task.checkCancellation()
            owner.showingPins = true
        }
    }

    func pinSettings() {
        let settings = backend.pins
        let enabled = settings["enabled"] as? Bool ?? false
        let comment = settings["autoComment"] as? Bool ?? true
        let ids = settings["pinnedApps"] as? [Int] ?? []
        var options = [
            toggle("Enable manifest pins", "Restart Steam to apply changes.", id: "pinning", value: enabled) {
                $0.storePins($1, comment, ids)
            },
            toggle("Selected games only", "Ignore pins from unselected games.", id: "pinComment", value: comment, enabled: enabled) {
                $0.storePins(enabled, $1, ids)
            }
        ]
        if enabled && comment {
            options.append(SettingRow(title: "Pinned games", subtitle: "\(ids.count) selected",
                control: button(showingPins ? "Hide" : "Choose Games", id: "viewPins") { owner in
                    if owner.showingPins {
                        owner.showingPins = false
                        owner.render()
                    } else { owner.readPins() }
                }))
        }
        group("Manifest pins", options)
        guard enabled && comment && showingPins else { return }
        let apps = backend.manifestGames.sorted { number($0, "appId") < number($1, "appId") }
        let rows = paged(apps).map { app in
            let id = number(app, "appId")
            return toggle(title(for: app), "\(number(app, "pins")) manifest entries",
                          id: "pin.\(id)", value: ids.contains(id), enabled: enabled && comment) { owner, state in
                var selected = Set(ids)
                if state { selected.insert(id) } else { selected.remove(id) }
                owner.storePins(enabled, comment, selected.sorted())
            }
        }
        group("Games", rows.isEmpty ? [SettingRow(title: "No game scripts found", control: label(""))] : rows)
        pagination(apps.count)
    }

    private func storePins(_ enabled: Bool, _ comment: Bool, _ ids: [Int]) {
        run("Saving pins…") { owner in
            try await owner.backend.savePins(enabled: enabled, comment: comment, ids: ids)
            if !enabled || !comment { owner.showingPins = false }
        }
    }
}
