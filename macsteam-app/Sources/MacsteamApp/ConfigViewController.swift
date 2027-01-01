// Mac-friendly editor for config.yaml.

import AppKit
import Combine

final class ConfigViewController: NSViewController {
    let store: ConfigStore

    private var detailContainer: NSView!
    private var settingsView: NSView?
    private var currentSection: Section = .settings

    var hideWhatsNewSwitch: GlassSwitch!
    private var hideCloudErrorsSwitch: GlassSwitch!
    var onHubcapChanged: (() -> Void)?
    private var hubcapButton: NSButton?
    private var hubcapStatus: NSTextField?
    private var hubcapUsage: Task<Void, Never>?
    private var validatingHubcap = false
    private var providerPopup: GlassPicker?
    private var luaToolsAccountLabel: NSTextField?
    private var luaToolsButton: NSButton?
    private var luaToolsBusy = false
    private var checkUpdateButton: NSButton?
    private var autoUpdateSwitch: GlassSwitch?
    private var updaterSub: AnyCancellable?

    private(set) lazy var appsCardList = buildAppsList()

    enum Section: String, CaseIterable {
        case settings = "Settings"
        case apps = "Apps"

        var symbol: String {
            switch self {
            case .settings:  return "gearshape"
            case .apps:      return "square.grid.2x2"
            }
        }

        var title: String { rawValue }
    }

    init(store: ConfigStore) {
        self.store = store
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: - View

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 540, height: 520))
        root.translatesAutoresizingMaskIntoConstraints = false
        detailContainer = root
        view = root
        showDetail(for: currentSection)
    }

    func select(section: Section) {
        if !isViewLoaded { currentSection = section; _ = view; return }
        if section == currentSection, detailContainer.subviews.contains(where: { !$0.isHidden }) { return }
        showDetail(for: section)
    }

    func reloadFromStore() {
        if isViewLoaded {
            if currentSection == .settings, let hideWhatsNewSwitch, let hideCloudErrorsSwitch {
                hideWhatsNewSwitch.state = store.config.hideWhatsNew ? .on : .off
                hideCloudErrorsSwitch.state = store.config.hideCloudErrors ? .on : .off
                return
            }
            settingsView = nil
            showDetail(for: currentSection)
        }
    }

    private func persisting(_ work: () throws -> Void) {
        do {
            try work()
        } catch {
            NSSound.beep()
            presentAlert("Couldn’t save config", error.localizedDescription, style: .warning)
        }
    }

    private func confirmDestructive(_ message: String, informative: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = informative
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Remove").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")     // .alertSecondButtonReturn
        return alert.runModal() == .alertFirstButtonReturn
    }

    // MARK: - Detail routing

    private func showDetail(for section: Section) {
        currentSection = section

        let content: NSView
        switch section {
        case .settings:
            if let cached = settingsView {
                content = cached
            } else {
                let built = buildSettingsDetail()
                settingsView = built
                content = built
            }
        case .apps:
            content = appsCardList.listView
        }
        for sub in detailContainer.subviews where sub !== content { sub.isHidden = true }
        if content.superview !== detailContainer {
            content.translatesAutoresizingMaskIntoConstraints = false
            detailContainer.addSubview(content)
            let m = Metrics.paneMargin
            NSLayoutConstraint.activate([
                content.topAnchor.constraint(equalTo: detailContainer.topAnchor, constant: m),
                content.leadingAnchor.constraint(equalTo: detailContainer.leadingAnchor, constant: m),
                content.trailingAnchor.constraint(equalTo: detailContainer.trailingAnchor, constant: -m),
                content.bottomAnchor.constraint(equalTo: detailContainer.bottomAnchor, constant: -m),
            ])
        }
        content.isHidden = false
    }

    private func buildSettingsDetail() -> NSView {
        hideWhatsNewSwitch = GlassSwitch()
        hideWhatsNewSwitch.state = store.config.hideWhatsNew ? .on : .off
        hideWhatsNewSwitch.target = self
        hideWhatsNewSwitch.action = #selector(settingsChanged)
        hideWhatsNewSwitch.setAccessibilityLabel("Hide What's New shelf")

        hideCloudErrorsSwitch = GlassSwitch()
        hideCloudErrorsSwitch.state = store.config.hideCloudErrors ? .on : .off
        hideCloudErrorsSwitch.target = self
        hideCloudErrorsSwitch.action = #selector(cloudErrorsChanged)
        hideCloudErrorsSwitch.setAccessibilityLabel("Hide Steam Cloud errors")

        let togglesCard = SettingsCard(rows: [
            SettingRow(title: "Hide What's New shelf",
                       subtitle: nil,
                       control: hideWhatsNewSwitch),
            SettingRow(title: "Hide Steam Cloud errors",
                       subtitle: "Hides notifications and skips launch warnings. Cloud sync stays on. Applies immediately while Steam is running.",
                       control: hideCloudErrorsSwitch),
        ])

        let generalHeader = settingsGroupLabel("General")

        // Updates section
        let updater = UpdaterManager.shared

        let btn = makeButton(title: "Check for Updates…", target: self,
                             action: #selector(checkForUpdatesTapped))
        btn.isEnabled = updater.canCheckForUpdates
        checkUpdateButton = btn

        let autoSwitch = GlassSwitch()
        autoSwitch.state = updater.automaticallyChecksForUpdates ? .on : .off
        autoSwitch.target = self
        autoSwitch.action = #selector(autoUpdateChanged)
        autoSwitch.setAccessibilityLabel("Automatically check for updates")
        autoUpdateSwitch = autoSwitch

        let updatesCard = SettingsCard(rows: [
            SettingRow(title: "Automatically check for updates",
                       subtitle: "Check for a new version when macSteam opens.",
                       control: autoSwitch),
            SettingRow(title: "Software Update",
                       subtitle: nil,
                       control: btn),
        ])

        let updatesHeader = settingsGroupLabel("Updates")

        updaterSub = updater.$canCheckForUpdates
            .receive(on: DispatchQueue.main)
            .sink { [weak self] can in self?.checkUpdateButton?.isEnabled = can }

        let popup = GlassPicker(frame: .zero)
        popup.addItems(withTitles: LuaProvider.allCases.map(\.title))
        popup.selectItem(at: LuaProvider.allCases.firstIndex(of: LuaProvider.current) ?? 0)
        popup.target = self
        popup.action = #selector(providerChanged)
        popup.setAccessibilityLabel("Install source within Steam")
        popup.toolTip = "Source for Lua and manifests. Changes apply immediately."
        providerPopup = popup

        let accountLabel = NSTextField(labelWithString: "Not signed in")
        accountLabel.font = Typography.caption
        accountLabel.textColor = Colors.secondaryText
        accountLabel.lineBreakMode = .byTruncatingTail
        accountLabel.translatesAutoresizingMaskIntoConstraints = false
        accountLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 154).isActive = true
        luaToolsAccountLabel = accountLabel
        let signInButton = makeButton(title: "Sign in with Discord", target: self,
                                      action: #selector(toggleLuaTools))
        luaToolsButton = signInButton
        let luaToolsControls = NSStackView(views: [accountLabel, signInButton])
        luaToolsControls.orientation = .vertical
        luaToolsControls.spacing = 4
        luaToolsControls.alignment = .trailing

        let hubcapLabel = NSTextField(labelWithString: "")
        hubcapLabel.font = Typography.caption
        hubcapLabel.textColor = Colors.secondaryText
        let manage = makeButton(title: "Connect…", target: self, action: #selector(manageHubcap))
        hubcapStatus = hubcapLabel
        hubcapButton = manage
        let hubcapControls = NSStackView(views: [hubcapLabel, manage])
        hubcapControls.orientation = .vertical
        hubcapControls.alignment = .trailing
        hubcapControls.spacing = 4
        refreshHubcap()

        let sourceCard = SettingsCard(rows: [
            SettingRow(title: "Install source within Steam",
                       subtitle: nil,
                       control: popup),
            SettingRow(title: "Hubcap", subtitle: "Manage your API key and daily usage.",
                       control: hubcapControls),
            SettingRow(title: "LuaTools / Discord",
                       subtitle: "Required for installs with LuaTools.",
                       control: luaToolsControls),
        ])
        let sourceHeader = settingsGroupLabel("Sources")
        refreshLuaToolsAuth()

        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.setAccessibilityElement(false)
        let name = NSTextField(labelWithString: "macSteam")
        name.font = .systemFont(ofSize: 23, weight: .bold)
        let version = NSTextField(labelWithString: "Version \(updater.currentVersion)")
        version.textColor = .secondaryLabelColor
        let identity = NSStackView(views: [name, version])
        identity.orientation = .vertical
        identity.alignment = .leading
        identity.spacing = 5
        let heading = NSStackView(views: [icon, identity])
        heading.alignment = .centerY
        heading.spacing = 12
        icon.widthAnchor.constraint(equalToConstant: 72).isActive = true
        icon.heightAnchor.constraint(equalTo: icon.widthAnchor).isActive = true

        let stack = NSStackView(views: [heading, generalHeader, togglesCard,
                                        updatesHeader, updatesCard, sourceHeader, sourceCard])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 11
        stack.setCustomSpacing(28, after: heading)
        stack.setCustomSpacing(29, after: togglesCard)
        stack.setCustomSpacing(29, after: updatesCard)
        stack.translatesAutoresizingMaskIntoConstraints = false
        for header in [generalHeader, updatesHeader, sourceHeader] {
            header.font = .systemFont(ofSize: 14, weight: .semibold)
            header.textColor = .labelColor
        }
        for card in [togglesCard, updatesCard, sourceCard] {
            card.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        }

        let scroll = makeScrollView()
        scroll.automaticallyAdjustsContentInsets = false
        let doc = SettingsDocument()
        doc.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = doc
        doc.addSubview(stack)
        let preferredWidth = stack.widthAnchor.constraint(equalToConstant: 612)
        preferredWidth.priority = .init(490)
        NSLayoutConstraint.activate([
            doc.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            doc.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            doc.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            stack.topAnchor.constraint(equalTo: doc.topAnchor, constant: 4),
            stack.bottomAnchor.constraint(equalTo: doc.bottomAnchor, constant: -20),
            stack.centerXAnchor.constraint(equalTo: doc.centerXAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualTo: doc.widthAnchor),
            preferredWidth,
        ])
        return scroll
    }

    private final class SettingsDocument: NSView {
        override var isFlipped: Bool { true }
    }

    @objc private func providerChanged() {
        LuaProvider.current = LuaProvider.allCases[providerPopup?.indexOfSelectedItem ?? 0]
    }

    @objc private func toggleLuaTools() {
        guard !luaToolsBusy else { return }
        luaToolsBusy = true
        luaToolsButton?.isEnabled = false
        luaToolsButton?.title = "Waiting for Discord…"
        Task { [weak self] in
            guard let self else { return }
            defer {
                self.luaToolsBusy = false
                self.luaToolsButton?.isEnabled = true
                self.refreshLuaToolsAuth()
            }
            if await LuaToolsAuth.shared.isSignedIn() {
                await LuaToolsAuth.shared.signOut()
                return
            }
            do {
                _ = try await LuaToolsAuth.shared.signIn()
                NSApp.activate(ignoringOtherApps: true)
            } catch {
                presentAlert("Couldn’t sign in with Discord",
                             error.localizedDescription, style: .warning)
            }
        }
    }

    private func refreshLuaToolsAuth() {
        Task { [weak self] in
            guard let self else { return }
            let signedIn = await LuaToolsAuth.shared.isSignedIn()
            let label = await LuaToolsAuth.shared.accountLabel()
            self.luaToolsAccountLabel?.stringValue =
                label.map { "Signed in as \($0)" } ?? "Not signed in"
            self.luaToolsButton?.title = signedIn ? "Sign out" : "Sign in with Discord"
        }
    }

    @objc private func settingsChanged() {
        persisting { try store.setHideWhatsNew(hideWhatsNewSwitch.state == .on) }
    }

    @objc private func cloudErrorsChanged() {
        persisting { try store.setHideCloudErrors(hideCloudErrorsSwitch.state == .on) }
    }

    private func refreshHubcap() {
        hubcapUsage?.cancel()
        let key = HubcapCredentialStore.apiKey
        hubcapButton?.title = key == nil ? "Connect…" : "Manage…"
        hubcapButton?.isEnabled = !validatingHubcap
        hubcapStatus?.stringValue = validatingHubcap ? "Validating…" : "Not connected"
        guard let key, !validatingHubcap else { return }
        hubcapStatus?.stringValue = "Checking…"
        hubcapUsage = Task { [weak self] in
            do {
                let stats = try await HubcapClient().userStats(apiKey: key)
                guard !Task.isCancelled else { return }
                self?.hubcapStatus?.stringValue = "Connected · \(stats.dailyUsage)/\(stats.dailyLimit)"
            } catch {
                guard !Task.isCancelled else { return }
                self?.hubcapStatus?.stringValue = "Couldn’t verify key"
            }
        }
    }

    @objc private func manageHubcap() {
        guard let window = view.window, !validatingHubcap else { return }
        let dialog = HubcapSettingsDialogController(apiKey: HubcapCredentialStore.apiKey) {
            NSWorkspace.shared.open(HubcapClient.apiKeysURL)
        }
        dialog.present(in: window) { [weak self] result in
            guard let self else { return }
            switch result {
            case .cancel: return
            case .disconnect:
                do {
                    try HubcapCredentialStore.remove()
                    self.onHubcapChanged?()
                    self.refreshHubcap()
                } catch { presentAlert("Couldn’t disconnect Hubcap", error.localizedDescription, style: .warning) }
            case .connect(let raw):
                self.validatingHubcap = true
                self.refreshHubcap()
                Task {
                    defer {
                        self.validatingHubcap = false
                        self.refreshHubcap()
                    }
                    do {
                        let key = try HubcapViewController.validateHubcapKey(raw)
                        _ = try await HubcapClient().userStats(apiKey: key)
                        try HubcapCredentialStore.save(key)
                        self.onHubcapChanged?()
                    } catch { presentAlert("Couldn’t connect to Hubcap", error.localizedDescription, style: .warning) }
                }
            }
        }
    }

    @objc private func checkForUpdatesTapped() {
        UpdaterManager.shared.checkForUpdates()
    }

    @objc private func autoUpdateChanged() {
        UpdaterManager.shared.automaticallyChecksForUpdates = (autoUpdateSwitch?.state == .on)
    }

    // MARK: Apps detail (Steam game cards)

    private func buildAppsList() -> AppCardListView {
        let list = AppCardListView(store: store)
        list.performRemoval = { [weak self] ids in
            guard let self else { return false }
            var ok = true
            self.persisting {
                do { try self.store.removeApps(ids) }
                catch { ok = false; throw error }
            }
            return ok
        }
        list.confirmRemoval = { [weak self, weak list] removed in
            guard let self, let list else { return false }
            let prompt = list.removalPrompt(for: removed)
            return self.confirmDestructive(prompt.title, informative: prompt.detail)
        }
        return list
    }

}

private final class CenteredSecureTextFieldCell: NSSecureTextFieldCell {
    override func drawingRect(forBounds rect: NSRect) -> NSRect {
        let base = super.drawingRect(forBounds: rect)
        let lineHeight: CGFloat
        if let font {
            lineHeight = ceil(font.ascender - font.descender + font.leading)
        } else {
            lineHeight = 17
        }
        let delta = floor((base.height - lineHeight) / 2)
        guard delta > 0 else { return base }
        return NSRect(x: base.minX, y: base.minY + delta, width: base.width, height: base.height - delta)
    }
}

@MainActor
private final class HubcapSettingsDialogController: NSObject {
    enum Result {
        case connect(String)
        case disconnect
        case cancel
    }

    private let openAPIKeys: () -> Void
    private let keyField = NSSecureTextField()
    private let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 466, height: 262),
                                styleMask: [.titled, .fullSizeContentView],
                                backing: .buffered, defer: false)

    init(apiKey: String?, openAPIKeys: @escaping () -> Void) {
        self.openAPIKeys = openAPIKeys
        super.init()
        panel.isReleasedWhenClosed = false
        panel.title = "Hubcap"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.hidesOnDeactivate = false
        guard let body = panel.contentView else { return }

        let connected = !(apiKey?.isEmpty ?? true)
        let glyph = NSImageView()
        glyph.image = NSImage(systemSymbolName: "key.fill", accessibilityDescription: nil)
        glyph.symbolConfiguration = .init(pointSize: 29, weight: .medium)
        glyph.contentTintColor = .controlAccentColor
        glyph.setAccessibilityElement(false)

        let title = NSTextField(labelWithString: connected ? "Hubcap Settings" : "Connect to Hubcap")
        title.font = .systemFont(ofSize: 21, weight: .bold)
        let subtitle = NSTextField(labelWithString: "Use your API key to access the Hubcap catalog.")
        subtitle.font = .systemFont(ofSize: 13)
        subtitle.textColor = .secondaryLabelColor
        let heading = NSStackView(views: [title, subtitle])
        heading.orientation = .vertical
        heading.alignment = .leading
        heading.spacing = 4
        let header = NSStackView(views: [glyph, heading])
        header.alignment = .centerY
        header.spacing = 16

        let label = NSTextField(labelWithString: "API Key")
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        let link = GlassButton(title: "Get API Key", target: self, action: #selector(openAPIKeysPressed))
        link.isBordered = false
        link.contentTintColor = .linkColor
        link.image = NSImage(systemSymbolName: "arrow.up.right", accessibilityDescription: nil)
        link.imagePosition = .imageTrailing
        link.font = .systemFont(ofSize: 12, weight: .medium)
        let inputHeader = NSStackView(views: [label, NSView(), link])
        inputHeader.alignment = .centerY

        keyField.cell = CenteredSecureTextFieldCell()
        keyField.isEditable = true
        keyField.isSelectable = true
        keyField.isBezeled = true
        keyField.drawsBackground = true
        keyField.usesSingleLineMode = true
        keyField.maximumNumberOfLines = 1
        keyField.lineBreakMode = .byClipping
        keyField.cell?.isScrollable = true
        keyField.bezelStyle = .roundedBezel
        keyField.controlSize = .large
        keyField.placeholderString = "Enter your Hubcap API key"
        keyField.stringValue = apiKey ?? ""
        keyField.font = .systemFont(ofSize: 14)
        keyField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        keyField.setAccessibilityLabel("Hubcap API key")
        panel.initialFirstResponder = keyField

        let hint = NSTextField(labelWithString: "Stored locally by macSteam.")
        hint.font = .systemFont(ofSize: 12)
        hint.textColor = .secondaryLabelColor
        let cancel = makeButton(title: "Cancel", target: self, action: #selector(cancelPressed))
        cancel.keyEquivalent = "\u{1b}"
        let save = makeButton(title: connected ? "Save" : "Connect", target: self, action: #selector(connectPressed))
        save.keyEquivalent = "\r"
        let disconnect = makeButton(title: "Disconnect", target: self, action: #selector(disconnectPressed))
        disconnect.hasDestructiveAction = true
        disconnect.isHidden = !connected
        let footer = NSStackView(views: [disconnect, NSView(), cancel, save])
        footer.alignment = .centerY
        footer.spacing = 10

        for v in [header, inputHeader, keyField, hint, footer] {
            v.translatesAutoresizingMaskIntoConstraints = false
            body.addSubview(v)
        }
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: body.topAnchor, constant: 26),
            header.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: 26),
            inputHeader.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 20),
            inputHeader.leadingAnchor.constraint(equalTo: body.leadingAnchor, constant: 26),
            inputHeader.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: -26),
            keyField.topAnchor.constraint(equalTo: inputHeader.bottomAnchor, constant: 7),
            keyField.leadingAnchor.constraint(equalTo: inputHeader.leadingAnchor),
            keyField.trailingAnchor.constraint(equalTo: inputHeader.trailingAnchor),
            keyField.heightAnchor.constraint(greaterThanOrEqualToConstant: 32),
            hint.leadingAnchor.constraint(equalTo: keyField.leadingAnchor, constant: 2),
            hint.topAnchor.constraint(equalTo: keyField.bottomAnchor, constant: 7),
            footer.leadingAnchor.constraint(equalTo: inputHeader.leadingAnchor),
            footer.trailingAnchor.constraint(equalTo: inputHeader.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: body.bottomAnchor, constant: -22),
            cancel.widthAnchor.constraint(greaterThanOrEqualToConstant: 82),
            save.widthAnchor.constraint(greaterThanOrEqualToConstant: 90)
        ])
    }

    func present(in owner: NSWindow, completion: @escaping (Result) -> Void) {
        owner.beginSheet(panel) { [self] response in
            defer { keyField.stringValue = "" }
            switch response {
            case .OK: completion(.connect(keyField.stringValue))
            case .alertSecondButtonReturn: completion(.disconnect)
            default: completion(.cancel)
            }
        }
    }

    @objc private func connectPressed() { panel.sheetParent?.endSheet(panel, returnCode: .OK) }
    @objc private func disconnectPressed() { panel.sheetParent?.endSheet(panel, returnCode: .alertSecondButtonReturn) }
    @objc private func cancelPressed() { panel.sheetParent?.endSheet(panel, returnCode: .cancel) }
    @objc private func openAPIKeysPressed() { openAPIKeys() }
}
