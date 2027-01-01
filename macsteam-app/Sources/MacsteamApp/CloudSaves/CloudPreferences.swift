import AppKit
import CloudRedirectKit

private final class StatusBannerView: NSStackView {
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyCardSurfaceColors()
    }
}

extension CloudSavesViewController {
    static let locations = [
        ("local", "This Mac"), ("folder", "Folder"), ("gdrive", "Google Drive"),
        ("onedrive", "OneDrive"), ("r2", "Cloudflare R2"), ("s3", "S3")
    ]

    var runtimeNeedsAction: Bool {
        let state = backend.deploy
        let hasSteam = state["slssteamInstalled"] as? Bool == true
        let installed = state["alreadyDeployed"] as? Bool == true
        let repair = state["needsRepair"] as? Bool == true
        let update = state["updateAvailable"] as? Bool == true
        return hasSteam && (!installed || repair || update)
    }

    func overview() {
        let state = backend.deploy
        let hasSteam = state["slssteamInstalled"] as? Bool == true
        let installed = state["alreadyDeployed"] as? Bool == true
        let repair = state["needsRepair"] as? Bool == true
        let needsRuntime = runtimeNeedsAction

        // Only show an installation/update/repair card when action is actually needed.
        // When CloudRedirect is installed and current, show a quiet status line instead.
        if !hasSteam {
            addStatusStrip(
                title: "Steam not found",
                detail: "Install Steam in Applications to enable CloudRedirect.",
                tone: .bad,
                showRefresh: true
            )
        } else if needsRuntime {
            let action = repair ? "Repair" : installed ? "Update" : "Install"
            let title = repair ? "CloudRedirect needs repair"
                : installed ? "CloudRedirect update available" : "Install CloudRedirect"
            let detail = repair ? "Installed files and Steam configuration differ. Quit Steam before repairing."
                : installed ? "A newer CloudRedirect runtime is ready. Quit Steam before updating."
                : "Required to redirect Steam Cloud saves. Quit Steam before installing."
            let installButton = button(action + "…", id: "install", enabled: true, prominent: true) { owner in
                owner.confirm("\(action) CloudRedirect?",
                              message: "This changes the Steam app in Applications. Quit Steam first. Your save files and cloud settings are kept.",
                              action: action) {
                    $0.changeRuntime(installed ? "update" : "deploy")
                }
            }
            group("Action needed", [SettingRow(title: title, subtitle: detail, control: installButton)])
        } else {
            let rawStatus = (state["statusMessage"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let isClosed = rawStatus.localizedCaseInsensitiveContains("closed")
            let isWaiting = rawStatus.localizedCaseInsensitiveContains("waiting")
            let isInactive = rawStatus.localizedCaseInsensitiveContains("inactive")
            let headline: String
            let detail: String
            let tone: StatusTone
            if isClosed {
                headline = "CloudRedirect is ready"
                detail = "Installed and up to date. Start Steam to sync cloud saves."
                tone = .ok
            } else if isWaiting {
                headline = "Waiting for Steam session"
                detail = "Installed and up to date."
                tone = .neutral
            } else if isInactive {
                headline = "CloudRedirect is inactive"
                detail = "Installed and up to date."
                tone = .neutral
            } else {
                headline = "CloudRedirect is active"
                detail = rawStatus.isEmpty || rawStatus == "CloudRedirect is active." ? "Installed and up to date." : rawStatus
                tone = .ok
            }
            addStatusStrip(title: headline, detail: detail, tone: tone, showRefresh: true)
        }

        let name = backend.text("accountName")
        let account = name.isEmpty ? "Managed games" : "Managed games for \(name)"
        let provider = backend.currentProvider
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
        } else if ["gdrive", "onedrive"].contains(provider) {
            storage.append(oauthRow(for: provider, needsRuntime: needsRuntime))
        }
        group("Storage", storage)
        if ["r2", "s3"].contains(provider) { objectStorageCard(provider, needsRuntime: needsRuntime) }
        group("Tools", [
            SettingRow(title: "Transfer cloud saves", subtitle: "Copy saves between two cloud providers.",
                control: button("Transfer…", id: "transfer") { $0.openTool(.transfer) }),
            SettingRow(title: "Steam Community files", subtitle: "Inspect or remove cloud files for app 760.",
                control: button("Files…", id: "overviewCommunity") { $0.openTool(.files(760, "")) })
        ])
    }

    private func addStatusStrip(title: String, detail: String, tone: StatusTone, showRefresh: Bool) {
        let icon = NSImageView()
        let symbol = tone == .neutral ? "checkmark.circle.fill" : tone.symbol
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        icon.symbolConfiguration = .init(pointSize: 16, weight: .medium)
        icon.contentTintColor = tone == .neutral ? .secondaryLabelColor : tone.color
        icon.setAccessibilityElement(false)
        icon.translatesAutoresizingMaskIntoConstraints = false
        icon.widthAnchor.constraint(equalToConstant: 20).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 20).isActive = true

        let headline = NSTextField(wrappingLabelWithString: title)
        headline.font = .systemFont(ofSize: 13.5, weight: .semibold)
        headline.textColor = .labelColor
        headline.setContentHuggingPriority(.defaultLow, for: .horizontal)
        headline.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let subtitle = NSTextField(wrappingLabelWithString: detail)
        subtitle.font = .systemFont(ofSize: 12)
        subtitle.textColor = .secondaryLabelColor
        subtitle.setContentHuggingPriority(.defaultLow, for: .horizontal)
        subtitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let labels = NSStackView(views: [headline, subtitle])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 2
        labels.setContentHuggingPriority(.defaultLow, for: .horizontal)

        var arranged: [NSView] = [icon, labels]
        if showRefresh {
            let spacer = NSView()
            spacer.setContentHuggingPriority(.init(1), for: .horizontal)
            spacer.setContentCompressionResistancePriority(.init(1), for: .horizontal)
            let reload = button("Refresh", id: "reload") { $0.reloadPreferences() }
            reload.setContentHuggingPriority(.required, for: .horizontal)
            reload.setContentCompressionResistancePriority(.required, for: .horizontal)
            arranged.append(spacer)
            arranged.append(reload)
        }

        let bar = StatusBannerView(views: arranged)
        bar.alignment = .centerY
        bar.distribution = .fill
        bar.spacing = 12
        bar.edgeInsets = NSEdgeInsets(top: 14, left: SettingsCard.hInset, bottom: 14, right: SettingsCard.hInset)
        bar.applyCardSurface()
        bar.identifier = .init("cloud.statusStrip")
        bar.setAccessibilityIdentifier("cloud.statusStrip")
        addFullWidth(bar, spacingAfter: 24)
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

    func settings() {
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

        let pinState = backend.pins
        let pinsEnabled = pinState["enabled"] as? Bool ?? false
        let pinComment = pinState["autoComment"] as? Bool ?? true
        let pinIDs = pinState["pinnedApps"] as? [Int] ?? []
        let scriptRows = [
            setting("Sync Lua scripts", "Merge scripts with the cloud archive. Existing scripts are kept.", "syncLuas"),
            toggle("Enable manifest pins", "Restart Steam to apply changes.", id: "pinning", value: pinsEnabled) {
                $0.storePins($1, pinComment, pinIDs)
            },
            toggle("Selected games only", "Ignore pins from unselected games.", id: "pinComment", value: pinComment, enabled: pinsEnabled) {
                $0.storePins(pinsEnabled, $1, pinIDs)
            }
        ]
        group("Scripts & manifest pins", scriptRows)

        if pinsEnabled && pinComment {
            let apps = backend.manifestGames.sorted { number($0, "appId") < number($1, "appId") }
            let rows = paged(apps).map { app in
                let id = number(app, "appId")
                return toggle(title(for: app), "\(number(app, "pins")) manifest entries",
                              id: "pin.\(id)", value: pinIDs.contains(id), enabled: pinsEnabled && pinComment) { owner, state in
                    var selected = Set(pinIDs)
                    if state { selected.insert(id) } else { selected.remove(id) }
                    owner.storePins(pinsEnabled, pinComment, selected.sorted())
                }
            }
            group("Pinned games · \(pinIDs.count) selected", rows.isEmpty ? [SettingRow(title: "No game scripts found", control: label(""))] : rows)
            pagination(apps.count)
        }

        if backend.deploy["alreadyDeployed"] as? Bool == true {
            group("Steam integration", [
                SettingRow(title: "Remove CloudRedirect",
                           subtitle: "Quit Steam first. Your saves, backups and provider settings are kept.",
                           control: button("Remove…", id: "remove") { owner in
                    owner.confirm("Remove CloudRedirect from Steam?",
                                  message: "Quit Steam first. Your saves, backups and provider settings will be kept.",
                                  action: "Remove", destructive: true) { $0.changeRuntime("undeploy") }
                })
            ])
        }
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
        field.setAccessibilityIdentifier("cloud." + id)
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
        }
    }

    private func storePins(_ enabled: Bool, _ comment: Bool, _ ids: [Int]) {
        run("Saving pins…") { owner in
            try await owner.backend.savePins(enabled: enabled, comment: comment, ids: ids)
            if enabled && comment && owner.backend.manifestGames.isEmpty {
                await owner.backend.refreshPins()
            }
        }
    }
}
