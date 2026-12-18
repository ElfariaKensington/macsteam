// Steam client management
import AppKit

final class SteamViewController: NSViewController {
    private let pane = MaintenancePane()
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
        pane.addGroup("Installation", rows: [
            SettingRow(title: "Steam integration", subtitle: "Install the macSteam component in Steam.",
                       control: installButton),
            SettingRow(title: "Steam client updates", subtitle: "Updates can affect compatibility.",
                       control: updateBlockButton)
        ])
        pane.addGroup("Recovery", rows: [
            SettingRow(title: "Remove macSteam", subtitle: "Replace Steam with a clean copy from Valve.",
                       control: uninstallButton),
            SettingRow(title: "Repair Steam",
                       subtitle: "Remove macSteam and reinstall the latest Steam client. This can take a few minutes.",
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
        guard !busy else { return }
        let status = SteamInstaller.status()
        let hasPayload = (bundledDylib != nil)
        let blockOn = SteamInstaller.updateBlockEnabled()

        let summary = summarize(status: status, blockOn: blockOn)
        presentStatus(summary.headline, detail: summary.detail, tone: summary.tone)
        pane.build.stringValue = currentBuildLine()
        pane.build.isHidden = pane.build.stringValue.isEmpty
        repairButton.isEnabled = MacCrab.status() != .steamMissing

        switch status {
        case .installed:
            installButton.title = "Reinstall"
            uninstallButton.isEnabled = true
            openButton.isEnabled = true
        case .outdated:
            installButton.title = "Update"
            uninstallButton.isEnabled = true
            openButton.isEnabled = true
        case .notInstalled:
            installButton.title = "Install"
            uninstallButton.isEnabled = false
            openButton.isEnabled = true
        case .foreign:
            installButton.title = "Install"
            uninstallButton.isEnabled = true
            openButton.isEnabled = true
        case .steamMissing:
            installButton.title = "Install"
            uninstallButton.isEnabled = false
            openButton.isEnabled = false
        }

        updateBlockButton.title = blockOn ? "Allow Updates" : "Block Updates"
        switch status {
        case .installed, .outdated: updateBlockButton.isEnabled = true
        default: updateBlockButton.isEnabled = false
        }

        installButton.isEnabled = hasPayload && status != .steamMissing
    }

    private struct Summary {
        let tone: StatusTone
        let headline: String
        let detail: String
    }

    private func summarize(status: SteamInstaller.Status, blockOn: Bool) -> Summary {
        switch status {
        case .steamMissing:
            return Summary(tone: .bad, headline: "Steam not found",
                           detail: "Steam isn't in your Applications folder. Install it from Valve, then come back.")
        case .installed:
            return blockOn
                ? Summary(tone: .ok, headline: "Installed", detail: "")
                : Summary(tone: .warn, headline: "Installed, updates allowed",
                          detail: "Steam can update its client. A future update will break macSteam until macSteam is updated to match.")
        case .outdated(let bundled, let deployed):
            return Summary(tone: .warn, headline: "Steam integration update available",
                           detail: "Click Update to upgrade the integration in Steam from v\(deployed) to v\(bundled).")
        case .notInstalled, .foreign:
            return Summary(tone: .ok, headline: "Ready to install",
                           detail: "Steam is present. Click Install to patch it.")
        }
    }

    private func buildIsOlder(_ lhs: String, than rhs: String) -> Bool {
        guard let l = Int(lhs), let r = Int(rhs) else { return false }
        return l < r
    }

    // MARK: - Actions

    @objc private func doInstall() {
        guard let dylib = bundledDylib else { return }

        switch MacCrab.status() {
        case .unsupported(let version):
            promptVersionFix(currentBuild: version, dylib: dylib)
        default:
            runInstall(dylib: dylib, pinFirst: false)
        }
    }

    private func promptVersionFix(currentBuild: String, dylib: URL) {
        let tooOld = buildIsOlder(currentBuild, than: MacCrab.supportedVersion)
        let alert = NSAlert()
        alert.alertStyle = .warning
        if tooOld {
            alert.messageText = "Steam version is older than the supported version"
            alert.informativeText = "Your Steam client is on a build of Steam that is older "
                + "than the build that macSteam supports. This installer can upgrade you to the "
                + "latest supported version of Steam, or you can install on your current "
                + "build\u{2026}at your own risk."
            alert.addButton(withTitle: "Update and Install")
        } else {
            alert.messageText = "Steam version is newer than the supported version!"
            alert.informativeText = "Your Steam client is on a build of Steam that is newer "
                + "than the build that macSteam supports! This installer can downgrade you to "
                + "the latest supported version of Steam, or you can install anyway on your "
                + "current build\u{2026}at your own risk."
            alert.addButton(withTitle: "Downgrade and Install")
        }
        alert.addButton(withTitle: "Install Anyway")
        alert.addButton(withTitle: "Cancel")

        switch alert.runModal() {
        case .alertFirstButtonReturn:  runInstall(dylib: dylib, pinFirst: true)
        case .alertSecondButtonReturn: runInstall(dylib: dylib, pinFirst: false)
        default: return
        }
    }

    private func runInstall(dylib: URL, pinFirst: Bool) {
        runBusy(verb: "Installing") { progress in
            switch SteamInstaller.status() {
            case .installed, .outdated:
                try SteamInstaller.install(sourceDylib: dylib)
            default:
                try MacCrab.ensurePristineBundle(progress: progress)
                if pinFirst { try MacCrab.pinToSupported(progress: progress) }
                try SteamInstaller.install(sourceDylib: dylib)
            }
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
        alert.informativeText = "macSteam blocks the Steam client from updating the client "
            + "itself. If you disable this behavior, a future Steam update will break macSteam "
            + "until macSteam is updated to match. You have been warned."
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

    func addGroup(_ title: String, rows: [SettingRow]) {
        let label = settingsGroupLabel(title)
        label.font = .systemFont(ofSize: 14, weight: .semibold)
        label.textColor = .labelColor
        let card = SettingsCard(rows: rows)
        column.addArrangedSubview(label)
        column.setCustomSpacing(10, after: label)
        column.addArrangedSubview(card)
        card.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
    }
}
