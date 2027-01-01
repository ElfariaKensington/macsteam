import AppKit
import CloudRedirectKit
import Combine

/// A macSteam settings pane. The session lives with the window, but is created
/// on first selection, so a normal launch does no CloudRedirect work.
@MainActor final class CloudSavesViewController: NSViewController {
    typealias Row = [String: Any]
    typealias Action = @MainActor (CloudSavesViewController, NSControl) -> Void
    typealias Operation = @MainActor (CloudSavesViewController) async throws -> Void

    private final class Document: NSView {
        override var isFlipped: Bool { true }
    }

    private final class ToastSurface: NSView {
        let backdrop = NSVisualEffectView()
        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            layer?.shadowColor = NSColor.black.cgColor
            layer?.shadowOpacity = 0.22
            layer?.shadowRadius = 14
            layer?.shadowOffset = CGSize(width: 0, height: -4)
            layer?.masksToBounds = false

            backdrop.material = .popover
            backdrop.blendingMode = .withinWindow
            backdrop.state = .active
            backdrop.wantsLayer = true
            backdrop.layer?.cornerRadius = 18
            backdrop.layer?.cornerCurve = .continuous
            backdrop.layer?.borderWidth = 0.5
            backdrop.layer?.masksToBounds = true
            backdrop.translatesAutoresizingMaskIntoConstraints = false
            addSubview(backdrop)
            NSLayoutConstraint.activate([
                backdrop.topAnchor.constraint(equalTo: topAnchor),
                backdrop.bottomAnchor.constraint(equalTo: bottomAnchor),
                backdrop.leadingAnchor.constraint(equalTo: leadingAnchor),
                backdrop.trailingAnchor.constraint(equalTo: trailingAnchor)
            ])
            updateBorder()
        }
        required init?(coder: NSCoder) { fatalError() }
        override func layout() {
            super.layout()
            layer?.shadowPath = CGPath(roundedRect: bounds, cornerWidth: 18, cornerHeight: 18, transform: nil)
        }
        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            updateBorder()
        }
        private func updateBorder() {
            effectiveAppearance.performAsCurrentDrawingAppearance { [weak self] in
                self?.backdrop.layer?.borderColor = Colors.hairline.cgColor
            }
        }
    }

    @MainActor private final class TabHost {
        let scroll = makeScrollView()
        let document = Document()
        let column = NSStackView()
        var actions: [ObjectIdentifier: Action] = [:]
        var credentialFields: [String: NSTextField] = [:]
        var idsField: NSTextField?
        var dirty = true

        init() {
            scroll.automaticallyAdjustsContentInsets = false
            scroll.translatesAutoresizingMaskIntoConstraints = false
            document.translatesAutoresizingMaskIntoConstraints = false
            scroll.documentView = document
            column.orientation = .vertical
            column.alignment = .leading
            column.spacing = 11
            column.translatesAutoresizingMaskIntoConstraints = false
            document.addSubview(column)
            let preferredWidth = column.widthAnchor.constraint(equalToConstant: 612)
            preferredWidth.priority = .init(490)
            NSLayoutConstraint.activate([
                document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
                document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
                document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
                column.topAnchor.constraint(equalTo: document.topAnchor, constant: 4),
                column.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -48),
                column.centerXAnchor.constraint(equalTo: document.centerXAnchor),
                column.widthAnchor.constraint(lessThanOrEqualTo: document.widthAnchor),
                preferredWidth
            ])
        }
    }

    let backend: BackendStore
    private let tabContainer = NSView()
    private let tabHosts: [CloudSection: TabHost] = Dictionary(uniqueKeysWithValues: CloudSection.allCases.map { ($0, TabHost()) })
    private let sheetHost = TabHost()
    private var activeHost: TabHost { tool == nil ? tabHosts[section]! : sheetHost }
    var scroll: ElasticScrollView { activeHost.scroll }
    private var document: Document { activeHost.document }
    private var column: NSStackView { activeHost.column }
    private var actions: [ObjectIdentifier: Action] {
        get { activeHost.actions }
        set { activeHost.actions = newValue }
    }
    var credentialFields: [String: NSTextField] {
        get { activeHost.credentialFields }
        set { activeHost.credentialFields = newValue }
    }
    var idsField: NSTextField? {
        get { activeHost.idsField }
        set { activeHost.idsField = newValue }
    }
    private let toast = ToastSurface(frame: .zero)
    private let statusIcon = NSImageView()
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let progress = NSProgressIndicator()
    private let progressLine = NSStackView()
    private let cancelButton = GlassButton()
    private let dismissButton = NSButton()
    private var dismissTask: Task<Void, Never>?
    private var observation: AnyCancellable?
    private var currentTask: Task<Void, Never>?
    private struct Position {
        var y: CGFloat = 0
        var offset = 0
    }
    private var positions: [CloudSection: Position] = [:]
    private var pendingSection: CloudSection?
    private var initialSection: CloudSection?
    private(set) var section: CloudSection = .overview
    let tool: CloudTool?
    var onSectionChange: (CloudSection) -> Void = { _ in }
    var onBusyChange: (Bool) -> Void = { _ in }
    var onFinish: () -> Void = {}
    private(set) var busy = false {
        didSet { onBusyChange(busy) }
    }
    private var isReady = false
    private let autoLoad: Bool
    private(set) var feedback = ""
    private var isFailure = false
    private var needsReload = false
    var credentialOptions: [String: Bool] = [:]
    var credentialValues: Row = [:]
    var idsDraft: String?
    private var isTransfer: Bool { tool == .transfer }
    var migrationSource = "gdrive"
    var migrationDestination = "onedrive"
    var scannedSource: String?
    var problemFiles: [Row]?
    var searchText = ""
    var listOffset = 0
    var backupOffset = 0
    var currentSelection: Set<String> = []
    var gameRows: [Row] { backend.games.sorted { title(for: $0).localizedStandardCompare(title(for: $1)) == .orderedAscending } }

    init(backend: BackendStore = BackendStore(startup: false, onDemand: true), autoLoad: Bool = true, tool: CloudTool? = nil) {
        self.tool = tool
        self.backend = backend
        self.autoLoad = autoLoad
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        view = NSView()
        let m = Metrics.paneMargin
        tabContainer.translatesAutoresizingMaskIntoConstraints = false
        tabContainer.wantsLayer = true
        view.addSubview(tabContainer)
        let hosts: [TabHost] = tool == nil ? CloudSection.allCases.map { tabHosts[$0]! } : [sheetHost]
        for host in hosts {
            tabContainer.addSubview(host.scroll)
            host.scroll.isHidden = host !== activeHost
            NSLayoutConstraint.activate([
                host.scroll.topAnchor.constraint(equalTo: tabContainer.topAnchor),
                host.scroll.leadingAnchor.constraint(equalTo: tabContainer.leadingAnchor),
                host.scroll.trailingAnchor.constraint(equalTo: tabContainer.trailingAnchor),
                host.scroll.bottomAnchor.constraint(equalTo: tabContainer.bottomAnchor)
            ])
        }
        toast.translatesAutoresizingMaskIntoConstraints = false
        toast.isHidden = true
        progressLine.translatesAutoresizingMaskIntoConstraints = false
        toast.backdrop.addSubview(progressLine)
        view.addSubview(toast)
        NSLayoutConstraint.activate([
            tabContainer.topAnchor.constraint(equalTo: view.topAnchor, constant: m),
            tabContainer.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: m),
            tabContainer.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -m),
            tabContainer.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -m),
            progressLine.topAnchor.constraint(equalTo: toast.topAnchor, constant: 8),
            progressLine.bottomAnchor.constraint(equalTo: toast.bottomAnchor, constant: -8),
            progressLine.leadingAnchor.constraint(equalTo: toast.leadingAnchor, constant: 14),
            progressLine.trailingAnchor.constraint(equalTo: toast.trailingAnchor, constant: -14),
            toast.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            toast.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -16),
            toast.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: m),
            toast.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -m),
            toast.widthAnchor.constraint(lessThanOrEqualToConstant: 540)
        ])
        configureProgress()
        if #available(macOS 15, *) {
            switch tool {
            case .transfer:
                isReady = true
                prepareMigration()
                render()
            case .files(let id, _):
                isReady = true
                if autoLoad { readFiles(id) } else { render() }
            case nil:
                if autoLoad { reloadPreferences() }
                else { isReady = true; render() }
            }
        } else {
            group("Cloud Saves", [
                SettingRow(title: "CloudRedirect requires macOS 15 or later.", control: label(""))
            ])
        }
    }

    private func configureProgress() {
        statusIcon.symbolConfiguration = .init(pointSize: 13, weight: .semibold)
        statusIcon.setAccessibilityElement(false)
        statusIcon.translatesAutoresizingMaskIntoConstraints = false
        statusIcon.widthAnchor.constraint(equalToConstant: 16).isActive = true
        statusIcon.heightAnchor.constraint(equalToConstant: 16).isActive = true
        statusLabel.font = .systemFont(ofSize: 12.5, weight: .medium)
        statusLabel.maximumNumberOfLines = 2
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.isSelectable = true
        statusLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusLabel.setContentCompressionResistancePriority(.required, for: .vertical)
        progress.style = .spinning
        progress.controlSize = .small
        progress.isDisplayedWhenStopped = false
        cancelButton.identifier = .init("cloud.cancel")
        cancelButton.title = "Cancel"
        cancelButton.action = #selector(cancelTransfer)
        cancelButton.target = self
        cancelButton.applyCapsuleStyle()
        cancelButton.controlSize = .small
        cancelButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        dismissButton.isBordered = false
        dismissButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Dismiss")
        dismissButton.symbolConfiguration = .init(pointSize: 10, weight: .semibold)
        dismissButton.contentTintColor = .secondaryLabelColor
        dismissButton.target = self
        dismissButton.action = #selector(dismissNotice)
        dismissButton.setAccessibilityIdentifier("cloud.dismissNotice")
        dismissButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        progressLine.alignment = .centerY
        progressLine.distribution = .fill
        progressLine.spacing = 8
        for item in [progress, statusIcon, statusLabel, cancelButton, dismissButton] { progressLine.addArrangedSubview(item) }
        observation = backend.$migrationStatus.sink { [weak self] text in
            guard let self, self.busy, self.isTransfer, !text.isEmpty else { return }
            self.statusLabel.stringValue = text
        }
    }

    @objc private func cancelTransfer() {
        cancelButton.isEnabled = false
        currentTask?.cancel()
        if isTransfer { backend.cancelMigration() }
    }

    @objc private func dismissNotice() {
        guard !busy else { return }
        dismissTask?.cancel()
        dismissTask = nil
        feedback = ""
        isFailure = false
        status("")
    }

    // Float progress and notices cleanly at the bottom without ever shifting content layout.
    private func status(_ text: String, cancellable: Bool = false) {
        dismissTask?.cancel()
        dismissTask = nil
        if text.isEmpty {
            toast.isHidden = true
            return
        }
        statusLabel.stringValue = text
        statusLabel.toolTip = text
        statusLabel.textColor = isFailure ? .systemRed : .labelColor
        progress.isHidden = !busy
        if busy {
            statusIcon.isHidden = true
        } else {
            statusIcon.isHidden = false
            statusIcon.image = NSImage(systemSymbolName: isFailure ? "exclamationmark.triangle.fill" : "checkmark.circle.fill",
                                       accessibilityDescription: nil)
            statusIcon.contentTintColor = isFailure ? .systemRed : .systemGreen
        }
        cancelButton.isHidden = !cancellable
        cancelButton.isEnabled = true
        dismissButton.isHidden = busy
        let wasHidden = toast.isHidden
        toast.isHidden = false
        if wasHidden && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            toast.alphaValue = 0
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.16
                toast.animator().alphaValue = 1
            }
        } else {
            toast.alphaValue = 1
        }
        if !busy && !isFailure {
            let expected = text
            dismissTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(4))
                guard let self, !Task.isCancelled, !self.busy, !self.isFailure, self.feedback == expected else { return }
                self.toast.isHidden = true
            }
        }
        NSAccessibility.post(element: statusLabel, notification: .valueChanged)
    }

    func reloadPreferences() {
        resetConnection()
        run("Checking CloudRedirect…") { owner in
            try await owner.backend.loadPreferences()
            owner.isReady = true
            await owner.loadProviderCredentialsIfNeeded()
        }
    }

    func run(_ message: String, cancellable: Bool = false, restoring: CGFloat? = nil, _ operation: @escaping Operation) {
        guard !busy else { return }
        if !credentialFields.isEmpty { captureCredentials() }
        if let idsField { idsDraft = idsField.stringValue }
        busy = true
        needsReload = false
        feedback = ""
        isFailure = false
        status(message, cancellable: cancellable)
        progress.startAnimation(nil)
        // Keep fields and keyboard position while the operation is in flight.
        documentControls(column).forEach { $0.isEnabled = false }
        currentTask = Task { [weak self] in
            guard let self else { return }
            do {
                try Task.checkCancellation()
                try await operation(self)
            }
            catch is CancellationError { self.feedback = "Cancelled." }
            catch {
                self.feedback = error.localizedDescription
                self.needsReload = error is CloudSettingsChanged
                self.isFailure = true
            }
            self.currentTask = nil
            self.busy = false
            self.progress.stopAnimation(nil)
            let pending = self.pendingSection ?? self.initialSection
            self.pendingSection = nil
            self.initialSection = self.isReady ? nil : pending
            if let pending, self.isReady, !self.needsReload, (!self.isFailure || cancellable),
               pending != self.section {
                self.select(pending)
            } else {
                self.render(scrollTo: restoring)
            }
        }
    }

    private func documentControls(_ root: NSView) -> [NSControl] {
        if let input = root as? NSTextField, input.isEditable { return [input] }
        if let control = root as? NSControl, actions[ObjectIdentifier(control)] != nil { return [control] }
        return root.subviews.flatMap { documentControls($0) }
    }

    func notice(_ value: String) { feedback = value }

    private var position: Position {
        Position(y: max(0, scroll.contentView.bounds.minY), offset: listOffset)
    }

    func select(_ section: CloudSection) {
        guard tool == nil else { return }
        if !isViewLoaded { _ = view }
        guard #available(macOS 15, *) else { onSectionChange(self.section); return }
        if busy {
            pendingSection = section
            if !isTransfer && !cancelButton.isHidden && section != self.section {
                currentTask?.cancel()
            } else if isReady && section != self.section {
                statusLabel.stringValue = "Finishing the current operation before opening \(section.title)…"
            }
            onSectionChange(self.section)
            return
        }
        if !isReady { initialSection = section }
        guard isReady, section != self.section else { onSectionChange(self.section); return }
        for case let picker as GlassPicker in documentControls(column) { picker.cancelOperation(nil) }
        if self.section == .settings { idsDraft = idsField?.stringValue }
        positions[self.section] = position
        let restore = positions[section] ?? Position()
        let oldHost = activeHost
        self.section = section
        let newHost = activeHost
        listOffset = restore.offset
        feedback = ""
        isFailure = false
        if view.window?.isVisible == true { tabContainer.animatePageChange() }
        oldHost.scroll.isHidden = true
        newHost.scroll.isHidden = false
        onSectionChange(section)
        status("")
        if newHost.dirty {
            render(scrollTo: restore.y, markOthersDirty: false)
        } else {
            let maxY = max(0, newHost.document.bounds.height - newHost.scroll.contentView.bounds.height)
            newHost.scroll.scrollImmediately(to: NSPoint(x: 0, y: min(maxY, max(0, restore.y))))
        }
        switch section {
        case .saves where backend.games.isEmpty && backend.backups.isEmpty:
            refreshSaves(restoring: restore.y)
        case .settings:
            let pinState = backend.pins
            if pinState["enabled"] as? Bool == true && (pinState["autoComment"] as? Bool ?? true) && backend.manifestGames.isEmpty {
                readPins()
            }
        default: break
        }
    }

    override func cancelOperation(_ sender: Any?) {
        if busy {
            if !isTransfer && !cancelButton.isHidden { cancelTransfer() }
        } else if tool != nil { onFinish() }
    }

    func render(scrollTo y: CGFloat? = nil, markOthersDirty: Bool = true) {
        if tool == nil, markOthersDirty {
            for (tab, host) in tabHosts where tab != section { host.dirty = true }
        }
        let host = activeHost
        let offset = y ?? host.scroll.contentView.bounds.minY
        let responder = view.window?.firstResponder
        let focused = responder as? NSControl ?? (responder as? NSTextView)?.delegate as? NSControl
        let oldControl = focused?.identifier
        for case let picker as GlassPicker in documentControls(host.column) { picker.cancelOperation(nil) }
        for child in host.column.arrangedSubviews { host.column.removeArrangedSubview(child); child.removeFromSuperview() }
        host.actions.removeAll(keepingCapacity: true)
        host.credentialFields.removeAll()
        host.idsField = nil
        if tool == nil {
            for (tab, item) in tabHosts { item.scroll.isHidden = tab != section }
            onSectionChange(section)
        }
        status(feedback)
        if isFailure && isReady && needsReload && tool == nil {
            host.column.addArrangedSubview(button("Refresh", id: "retrySettings", prominent: true) { owner in
                owner.idsDraft = nil
                owner.positions = [:]
                owner.searchText = ""
                owner.problemFiles = nil
                owner.listOffset = 0
                owner.backupOffset = 0
                owner.section = .overview
                owner.reloadPreferences()
            })
        }
        guard isReady else {
            host.column.addArrangedSubview(button("Retry", id: "retry", prominent: true) { $0.reloadPreferences() })
            return
        }
        switch tool {
        case .transfer: migration()
        case .files(let id, _): files(id)
        case nil:
            switch section {
            case .overview: overview()
            case .saves: saves()
            case .settings: settings()
            }
        }
        host.dirty = false
        view.layoutSubtreeIfNeeded()
        let maxY = max(0, host.document.bounds.height - host.scroll.contentView.bounds.height)
        host.scroll.scrollImmediately(to: NSPoint(x: 0, y: min(maxY, max(0, offset))))
        if view.window?.isKeyWindow == true {
            let controls = documentControls(host.column)
            let target = controls.first(where: { $0.identifier == oldControl && oldControl != nil })
            if let target { view.window?.makeFirstResponder(target) }
        }
    }

    func addFullWidth(_ item: NSView, spacingAfter: CGFloat? = nil) {
        item.translatesAutoresizingMaskIntoConstraints = false
        column.addArrangedSubview(item)
        item.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
        if let spacingAfter { column.setCustomSpacing(spacingAfter, after: item) }
    }

    func group(_ title: String, _ rows: [SettingRow]) {
        guard !rows.isEmpty else { return }
        column.addArrangedSubview(settingsGroupLabel(title))
        let card = SettingsCard(rows: rows)
        addFullWidth(card)
        column.setCustomSpacing(29, after: card)
    }

    func label(_ value: String) -> NSTextField {
        let field = NSTextField(labelWithString: value)
        field.textColor = Colors.secondaryText
        field.font = Typography.caption
        return field
    }

    func bind(_ control: NSControl, _ identifier: String, _ action: @escaping Action) {
        control.identifier = .init("cloud." + identifier)
        control.setAccessibilityIdentifier("cloud." + identifier)
        control.target = self
        control.action = #selector(trigger(_:))
        actions[ObjectIdentifier(control)] = action
    }

    @objc private func trigger(_ sender: NSControl) {
        guard sender.isEnabled && !busy else { return }
        actions[ObjectIdentifier(sender)]?(self, sender)
    }

    func button(_ title: String, id: String, enabled: Bool = true, prominent: Bool = false,
                _ action: @escaping @MainActor (CloudSavesViewController) -> Void) -> NSButton {
        let control = makeButton(title: title, target: self, action: #selector(trigger(_:)))
        // The glass renderer uses bezelColor for the tinted capsule. Keep
        // Return free for text fields and never bind it to installs or copies.
        if prominent && enabled { control.bezelColor = .controlAccentColor }
        control.isEnabled = enabled
        bind(control, id) { owner, _ in action(owner) }
        return control
    }

    func toggle(_ title: String, _ subtitle: String?, id: String, value: Bool, enabled: Bool = true,
                _ action: @escaping @MainActor (CloudSavesViewController, Bool) -> Void) -> SettingRow {
        let control = GlassSwitch()
        control.state = value ? .on : .off
        control.isEnabled = enabled
        bind(control, id) { owner, sender in action(owner, (sender as? GlassSwitch)?.state == .on) }
        return SettingRow(title: title, subtitle: subtitle, control: control)
    }

    func picker(_ choices: [(String, String)], selected: String, id: String,
                _ action: @escaping @MainActor (CloudSavesViewController, String) -> Void) -> GlassPicker {
        let picker = GlassPicker()
        picker.preferredWidth = 150
        picker.addItems(withTitles: choices.map(\.1))
        picker.selectItem(at: choices.firstIndex { $0.0 == selected } ?? 0)
        bind(picker, id) { owner, sender in
            guard let index = (sender as? GlassPicker)?.indexOfSelectedItem, choices.indices.contains(index) else { return }
            action(owner, choices[index].0)
        }
        return picker
    }

    func confirm(_ title: String, message: String, action: String, destructive: Bool = false,
                 _ completion: @escaping @MainActor (CloudSavesViewController) -> Void) {
        guard let window = view.window, window.attachedSheet == nil else { return }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        let proceed = alert.addButton(withTitle: action)
        proceed.hasDestructiveAction = destructive
        let cancel = alert.addButton(withTitle: "Cancel")
        if destructive { proceed.keyEquivalent = ""; cancel.keyEquivalent = "\r" }
        alert.beginSheetModal(for: window) { [weak self] choice in
            guard let self, choice == .alertFirstButtonReturn else { return }
            completion(self)
        }
    }
}
