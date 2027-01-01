// Steam client management
import AppKit

final class SteamViewController: NSViewController {
    private let pane = MaintenancePane()
    private var actionGroup: NSView!
    private var installRow: SettingRow!
    private var installButton: NSButton!
    private var uninstallButton: NSButton!
    private var updateBlockButton: NSButton!
    private var repairButton: NSButton!
    private var openButton: NSButton!
    private var busy = false
    var spinner: NSProgressIndicator { pane.spinner }

    private var bundledDylib: URL? {
        Bundle.main.url(forResource: "macsteam", withExtension: "dylib")
    }

    override func loadView() {
        installButton = makeButton(title: "Install", target: self, action: #selector(doInstall))
        installButton.keyEquivalent = "\r"
        uninstallButton = makeButton(title: "Uninstall", target: self, action: #selector(doUninstall))
        updateBlockButton = makeButton(title: "Allow Updates", target: self, action: #selector(toggleUpdateBlock))
        openButton = makeButton(title: "Open Steam", target: self, action: #selector(openSteam))

        repairButton = makeButton(title: "Repair…", target: self, action: #selector(doRepair))
        pane.addHeader(openButton: openButton)
        installRow = SettingRow(
            title: "Steam integration",
            subtitle: "Install macSteam on Steam build \(MacCrab.supportedVersion).",
            control: installButton
        )
        actionGroup = pane.addGroup("Action needed", rows: [installRow])
        pane.addGroup("Steam updates", rows: [
            SettingRow(title: "Steam client updates", subtitle: "Installation blocks automatic client updates, including security fixes.",
                       control: updateBlockButton)
        ])
        pane.addGroup("Recovery", rows: [
            SettingRow(title: "Remove macSteam", subtitle: "Replace Steam with a clean copy from Valve.",
                       control: uninstallButton),
            SettingRow(title: "Repair Steam",
                       subtitle: "Remove macSteam and restore Steam build \(MacCrab.supportedVersion).",
                       control: repairButton)
        ])
        view = pane.scroll
        refresh()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        refresh()
    }

    // MARK: - Status rendering

    func refresh() {
        guard !busy, isViewLoaded else { return }
        let status = SteamInstaller.status()
        let hasPayload = (bundledDylib != nil)
        let blockOn = SteamInstaller.updateBlockEnabled()

        let current = MacCrab.detectedVersion()
        let change = MacCrab.requiredChange(for: current)
        let summary = summarize(status: status, blockOn: blockOn, current: current, change: change)
        presentStatus(summary.headline, detail: summary.detail, tone: summary.tone)
        pane.build.stringValue = "Current Steam Build: \(current.map(String.init) ?? "unknown")"
        pane.build.isHidden = status == .steamMissing
        repairButton.isEnabled = status != .steamMissing
        openButton.isEnabled = status != .steamMissing

        let needsAction = SteamInstaller.needsAction(status: status, change: change)
        actionGroup.isHidden = !needsAction
        installButton.title = SteamInstaller.installTitle(status: status, change: change)
        installButton.keyEquivalent = needsAction ? "\r" : ""
        if needsAction {
            let rowTitle: String
            let rowSubtitle: String
            if let change {
                rowTitle = "\(change.rawValue) Steam integration"
                rowSubtitle = "Install Steam build \(MacCrab.supportedVersion) and macSteam."
            } else if case .outdated = status {
                rowTitle = "Update macSteam library"
                rowSubtitle = "Install the updated macSteam library and Steam signatures."
            } else {
                rowTitle = "Steam integration"
                rowSubtitle = "Install macSteam on Steam build \(MacCrab.supportedVersion)."
            }
            installRow.setText(title: rowTitle, subtitle: rowSubtitle)
        }
        switch status {
        case .installed, .outdated, .foreign: uninstallButton.isEnabled = true
        default: uninstallButton.isEnabled = false
        }

        updateBlockButton.title = blockOn ? "Allow Updates" : "Block Updates"
        updateBlockButton.isEnabled = status != .steamMissing && (blockOn || SteamInstaller.isDeployed(status))

        installButton.isEnabled = hasPayload && needsAction
    }

    private struct Summary {
        let tone: StatusTone
        let headline: String
        let detail: String
    }

    private func summarize(status: SteamInstaller.Status, blockOn: Bool, current: UInt64?, change: MacCrab.Change?) -> Summary {
        if status != .steamMissing, let change {
            let headline = current == nil ? "Steam build unknown" : "\(change.rawValue) Steam to continue"
            return Summary(tone: .warn, headline: headline,
                           detail: "Choose \(change.rawValue) to install Steam \(MacCrab.supportedVersion) and macSteam, then block automatic client updates.")
        }
        switch status {
        case .steamMissing:
            return Summary(tone: .bad, headline: "Steam not found",
                           detail: "Steam isn't in your Applications folder. Install it from Valve, then come back.")
        case .installed:
            return blockOn
                ? Summary(tone: .ok, headline: "Installed", detail: "macSteam library is installed and up to date.")
                : Summary(tone: .warn, headline: "Installed, updates allowed",
                          detail: "Steam can update its client. macSteam will stay inactive on builds without matching signatures.")
        case .outdated(let bundled, let deployed):
            let detail: String
            if !deployed.isEmpty && !bundled.isEmpty && deployed != bundled {
                detail = "A newer macSteam library is ready (v\(deployed) → v\(bundled)). Click Update to apply it."
            } else {
                detail = "The macSteam library or Steam signatures changed. Click Update to apply the update."
            }
            return Summary(tone: .warn, headline: "macSteam library update available", detail: detail)
        case .notInstalled, .foreign:
            return Summary(tone: .ok, headline: "Ready to install",
                           detail: "Steam is present. Click Install to patch it.")
        }
    }

    // MARK: - Actions

    @objc private func doInstall() {
        guard let dylib = bundledDylib else { return }
        let current = MacCrab.detectedVersion()
        let change = MacCrab.requiredChange(for: current)
        if let change {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "\(change.rawValue) Steam to build \(MacCrab.supportedVersion)?"
            let reason = current.map { "Your current Steam build is \($0)." }
                ?? "The installed Steam build could not be identified."
            alert.informativeText = "\(reason) macSteam will close Steam, install the supported build from Valve and block automatic client updates, including security fixes. You can allow updates again on this page."
            alert.addButton(withTitle: "\(change.rawValue) and Install")
            alert.addButton(withTitle: "Cancel")
            guard alert.runModal() == .alertFirstButtonReturn else { return }
        }

        runBusy(verb: "Installing") { progress in
            try MacCrab.validateTarget()
            if !SteamInstaller.isDeployed(SteamInstaller.status()) {
                try MacCrab.ensurePristineBundle(progress: progress)
            }
            if change != nil {
                try MacCrab.pinToSupported(progress: progress)
            }
            try SteamInstaller.install(sourceDylib: dylib)
        }
    }

    @objc private func doUninstall() {
        let alert = NSAlert()
        alert.messageText = "Uninstall macSteam from Steam?"
        alert.informativeText = "This downloads a clean, Valve-signed Steam and replaces the "
            + "installed one, removing macSteam completely. Takes a few minutes."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Uninstall")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        runBusy(verb: "Uninstalling") { progress in try MacCrab.uninstallToStock(progress: progress) }
    }

    @objc private func toggleUpdateBlock() {
        guard SteamInstaller.updateBlockEnabled() else {
            runBusy { _ in try SteamInstaller.enableUpdateBlock() }
            return
        }
        let alert = NSAlert()
        alert.messageText = "Allow Steam to update?"
        alert.informativeText = "Steam will receive client updates and security fixes again. "
            + "If a new build has no matching signatures, macSteam will stay inactive."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        runBusy { _ in try SteamInstaller.disableUpdateBlock() }
    }

    @objc private func openSteam() {
        NSWorkspace.shared.open(Paths.steamApp)
    }

    private func runBusy(verb: String = "Working",
                         _ work: @escaping @Sendable (@escaping @Sendable (String) -> Void) throws -> Void) {
        presentStatus("\(verb)…", detail: "", tone: .neutral)
        MacsteamApp.runBusy(spinner: spinner, setBusy: { [self] busy in
            setBusy(busy)
        }, refresh: { [self] in refresh() }, work: { [weak self] in
            try work { message in
                DispatchQueue.main.async { self?.pane.detail.stringValue = message }
            }
        })
    }

    func presentStatus(_ title: String, detail: String, tone: StatusTone) {
        let symbol = tone == .neutral ? "arrow.triangle.2.circlepath" : tone.symbol
        pane.glyph.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        pane.glyph.contentTintColor = tone.color
        pane.headline.stringValue = title
        pane.detail.stringValue = detail
    }

    func setBusy(_ busy: Bool) {
        self.busy = busy
        if busy {
            [installButton, uninstallButton, updateBlockButton, openButton, repairButton].forEach {
                $0?.isEnabled = false
            }
        }
    }
}

// MARK: - Steam page layout

@MainActor
private final class MaintenancePane {
    private final class Document: NSView {
        override var isFlipped: Bool { true }
    }

    let scroll = makeScrollView()
    let glyph = NSImageView()
    let headline = NSTextField(wrappingLabelWithString: "")
    let detail = NSTextField(wrappingLabelWithString: "")
    let build = NSTextField(labelWithString: "")
    let spinner = NSProgressIndicator()
    private let column = NSStackView()

    init() {
        let document = Document()
        document.translatesAutoresizingMaskIntoConstraints = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.documentView = document
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 26
        column.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(column)

        let fill = column.widthAnchor.constraint(equalToConstant: 612)
        fill.priority = .init(490)
        NSLayoutConstraint.activate([
            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            column.topAnchor.constraint(equalTo: document.topAnchor, constant: 26),
            column.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -30),
            column.centerXAnchor.constraint(equalTo: document.centerXAnchor),
            column.leadingAnchor.constraint(greaterThanOrEqualTo: document.leadingAnchor, constant: Metrics.paneMargin),
            column.widthAnchor.constraint(lessThanOrEqualToConstant: 612),
            fill
        ])
    }

    func addHeader(openButton: NSButton) {
        let icon = NSImageView()
        if FileManager.default.fileExists(atPath: Paths.steamApp.path) {
            icon.image = NSWorkspace.shared.icon(forFile: Paths.steamApp.path)
            icon.imageScaling = .scaleProportionallyUpOrDown
        } else {
            icon.image = NSImage(systemSymbolName: "gamecontroller.fill", accessibilityDescription: nil)
            icon.symbolConfiguration = .init(pointSize: 41, weight: .medium)
            icon.contentTintColor = .controlAccentColor
        }
        icon.setAccessibilityElement(false)
        let name = NSTextField(labelWithString: "Steam")
        name.font = .systemFont(ofSize: 23, weight: .bold)
        build.font = Typography.body
        build.textColor = .secondaryLabelColor
        build.lineBreakMode = .byTruncatingTail
        build.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let identity = NSStackView(views: [name, build])
        identity.orientation = .vertical
        identity.alignment = .leading
        identity.spacing = 4
        let header = NSStackView(views: [icon, identity, NSView(), openButton])
        header.alignment = .centerY
        header.spacing = 12
        openButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        column.addArrangedSubview(header)
        column.setCustomSpacing(18, after: header)

        glyph.symbolConfiguration = .init(pointSize: 16, weight: .medium)
        glyph.setAccessibilityElement(false)
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        headline.font = .systemFont(ofSize: 14, weight: .semibold)
        detail.font = Typography.body
        detail.textColor = .secondaryLabelColor
        let text = NSStackView(views: [headline, detail])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 4
        let status = NSStackView(views: [glyph, text, spinner])
        status.alignment = .top
        status.spacing = 8
        column.addArrangedSubview(status)
        NSLayoutConstraint.activate([
            header.widthAnchor.constraint(equalTo: column.widthAnchor),
            icon.widthAnchor.constraint(equalToConstant: 66),
            icon.heightAnchor.constraint(equalToConstant: 66),
            status.widthAnchor.constraint(equalTo: column.widthAnchor),
            glyph.widthAnchor.constraint(equalToConstant: 20),
            glyph.heightAnchor.constraint(equalToConstant: 18),
            headline.widthAnchor.constraint(equalTo: text.widthAnchor),
            detail.widthAnchor.constraint(equalTo: text.widthAnchor),
            text.widthAnchor.constraint(equalTo: status.widthAnchor, constant: -52),
            spinner.widthAnchor.constraint(equalToConstant: 16),
            spinner.heightAnchor.constraint(equalToConstant: 16)
        ])
    }

    @discardableResult
    func addGroup(_ title: String, rows: [SettingRow]) -> NSView {
        let label = settingsGroupLabel(title)
        label.font = .systemFont(ofSize: 14, weight: .semibold)
        label.textColor = .labelColor
        let card = SettingsCard(rows: rows)
        let group = NSStackView(views: [label, card])
        group.orientation = .vertical
        group.alignment = .leading
        group.spacing = 10
        group.translatesAutoresizingMaskIntoConstraints = false
        column.addArrangedSubview(group)
        NSLayoutConstraint.activate([
            group.widthAnchor.constraint(equalTo: column.widthAnchor),
            card.widthAnchor.constraint(equalTo: group.widthAnchor),
        ])
        return group
    }
}
