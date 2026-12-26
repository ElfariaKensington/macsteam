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

    let backend: BackendStore
    let scroll = makeScrollView()
    private let document = Document()
    private let column = NSStackView()
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let progress = NSProgressIndicator()
    private let progressLine = NSStackView()
    private let cancelButton = GlassButton()
    private var observation: AnyCancellable?
    private var currentTask: Task<Void, Never>?
    private var actions: [ObjectIdentifier: Action] = [:]
    private struct Position {
        var y: CGFloat = 0
        var offset = 0
    }
    private var positions: [CloudSection: Position] = [:]
    private var pendingSection: CloudSection?
    private var initialSection: CloudSection?
    private(set) var section: CloudSection = .storage
    let tool: CloudTool?
    var onSectionChange: (CloudSection) -> Void = { _ in }
    var onBusyChange: (Bool) -> Void = { _ in }
    var onFinish: () -> Void = {}
    private(set) var busy = false {
        didSet { onBusyChange(busy) }
    }
    private var scrollTop: NSLayoutConstraint!
    private var belowStatus: NSLayoutConstraint!
    private var isReady = false
    private let autoLoad: Bool
    private(set) var feedback = ""
    private var isFailure = false
    private var needsReload = false
    var connectionProvider: String?
    var showingPins = false
    var credentialFields: [String: NSTextField] = [:]
    var credentialOptions: [String: Bool] = [:]
    var credentialValues: Row = [:]
    var idsField: NSTextField?
    var idsDraft: String?
    private var isTransfer: Bool { tool == .transfer || section == .migration }
    var migrationSource = "gdrive"
    var migrationDestination = "onedrive"
    var scannedSource: String?
    var problemFiles: [Row]?
    var searchText = ""
    var listOffset = 0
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
        scroll.automaticallyAdjustsContentInsets = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(scroll)
        document.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = document
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 11
        column.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(column)

        let m = Metrics.paneMargin
        scrollTop = scroll.topAnchor.constraint(equalTo: view.topAnchor, constant: m)
        progressLine.translatesAutoresizingMaskIntoConstraints = false
        progressLine.isHidden = true
        view.addSubview(progressLine)
        belowStatus = scroll.topAnchor.constraint(equalTo: progressLine.bottomAnchor, constant: 10)
        let preferredWidth = column.widthAnchor.constraint(equalToConstant: 612)
        preferredWidth.priority = .init(490)
        NSLayoutConstraint.activate([
            scrollTop,
            progressLine.leadingAnchor.constraint(equalTo: column.leadingAnchor),
            progressLine.trailingAnchor.constraint(equalTo: column.trailingAnchor),
            progressLine.topAnchor.constraint(equalTo: view.topAnchor, constant: m),
            scroll.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: m),
            scroll.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -m),
            scroll.bottomAnchor.constraint(equalTo: view.bottomAnchor, constant: -m),
            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            column.topAnchor.constraint(equalTo: document.topAnchor, constant: 4),
            column.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -20),
            column.centerXAnchor.constraint(equalTo: document.centerXAnchor),
            column.widthAnchor.constraint(lessThanOrEqualTo: document.widthAnchor),
            preferredWidth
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
        statusLabel.font = Typography.caption
        statusLabel.maximumNumberOfLines = 3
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
        progressLine.alignment = .centerY
        progressLine.distribution = .fill
        cancelButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        progressLine.spacing = 8
        for item in [progress, statusLabel, cancelButton] { progressLine.addArrangedSubview(item) }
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

    // Keep progress and errors visible without jumping a long list back to its start.
    private func status(_ text: String, cancellable: Bool = false) {
        if text.isEmpty {
            belowStatus.isActive = false
            scrollTop.isActive = true
            progressLine.isHidden = true
        } else {
            statusLabel.stringValue = text
            statusLabel.toolTip = text
            statusLabel.textColor = isFailure ? .systemRed : .secondaryLabelColor
            progress.isHidden = !busy
            cancelButton.isHidden = !cancellable
            cancelButton.isEnabled = true
            progressLine.isHidden = false
            scrollTop.isActive = false
            belowStatus.isActive = true
            NSAccessibility.post(element: statusLabel, notification: .valueChanged)
        }
    }

    func reloadPreferences() {
        resetConnection()
        run("Checking CloudRedirect…") { owner in
            try await owner.backend.loadPreferences()
            owner.isReady = true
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
        if self.section == .sync { idsDraft = idsField?.stringValue }
        if self.section == .storage { resetConnection() }
        positions[self.section] = position
        let restore = positions[section] ?? Position()
        self.section = section
        if section == .migration { prepareMigration() }
        listOffset = restore.offset
        feedback = ""
        isFailure = false
        if view.window?.isVisible == true { scroll.animatePageChange() }
        render(scrollTo: restore.y)
        switch section {
        case .library: refreshLibrary(restoring: restore.y)
        case .backups:
            run("Reading backups…", cancellable: true, restoring: restore.y) { await $0.backend.readBackups() }
        case .pins where showingPins: readPins()
        default: break
        }
    }

    override func cancelOperation(_ sender: Any?) {
        if busy {
            if !isTransfer && !cancelButton.isHidden { cancelTransfer() }
        } else if tool != nil { onFinish() }
    }

    func render(scrollTo y: CGFloat? = nil) {
        let offset = y ?? scroll.contentView.bounds.minY
        let responder = view.window?.firstResponder
        let focused = responder as? NSControl ?? (responder as? NSTextView)?.delegate as? NSControl
        let oldControl = focused?.identifier
        for case let picker as GlassPicker in documentControls(column) { picker.cancelOperation(nil) }
        for child in column.arrangedSubviews { column.removeArrangedSubview(child); child.removeFromSuperview() }
        actions.removeAll(keepingCapacity: true)
        credentialFields.removeAll()
        idsField = nil
        if tool == nil { onSectionChange(section) }
        status(feedback)
        if isFailure && isReady && needsReload && tool == nil {
            column.addArrangedSubview(button("Refresh", id: "retrySettings", prominent: true) { owner in
                owner.idsDraft = nil
                owner.positions = [:]
                owner.searchText = ""
                owner.problemFiles = nil
                owner.listOffset = 0
                owner.showingPins = false
                owner.section = .storage
                owner.reloadPreferences()
            })
        }
        guard isReady else {
            column.addArrangedSubview(button("Retry", id: "retry", prominent: true) { $0.reloadPreferences() })
            return
        }
        switch tool {
        case .transfer: migration()
        case .files(let id, _): files(id)
        case nil:
            switch section {
            case .storage: overview()
            case .sync: syncSettings()
            case .pins: pinSettings()
            case .migration: migration()
            case .library: library()
            case .backups: backups()
            }
        }
        view.layoutSubtreeIfNeeded()
        let maxY = max(0, document.bounds.height - scroll.contentView.bounds.height)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: min(maxY, max(0, offset))))
        scroll.reflectScrolledClipView(scroll.contentView)
        if view.window?.isKeyWindow == true {
            let controls = documentControls(column)
            let target = controls.first(where: { $0.identifier == oldControl && oldControl != nil })
            if let target { view.window?.makeFirstResponder(target) }
        }
    }

    func addFullWidth(_ item: NSView) {
        item.translatesAutoresizingMaskIntoConstraints = false
        column.addArrangedSubview(item)
        item.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true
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
