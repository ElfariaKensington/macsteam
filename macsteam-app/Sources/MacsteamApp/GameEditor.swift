import AppKit

/// Each document-modal sheet owns its pending changes until Save.
@MainActor
final class GameEditor: NSViewController {
    enum Kind: String { case achievements = "Achievements", onlineFix = "OnlineFix" }
    let kind: Kind
    let id: Int
    let gameName: String
    private let cover: NSImage?
    private let content = NSView()
    private let save = GlassButton()
    private let cancel = GlassButton()
    private var commit: (() -> Void)?
    private var picker: AchievementPicker?
    var onClose: (() -> Void)?
    var loading: Task<Void, Never>?

    init(kind: Kind, id: Int, name: String, cover: NSImage?) {
        self.kind = kind
        self.id = id
        gameName = name
        self.cover = cover
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    func sizeForPresentation(in window: NSWindow) {
        let height: CGFloat = kind == .achievements ? 596 : 536
        preferredContentSize = NSSize(width: kind == .achievements ? 584 : 508,
                                      height: min(height, max(380, window.contentLayoutRect.height - 30)))
        view.setFrameSize(preferredContentSize)
    }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 520, height: 536))
        view = root
        let column = NSView()
        let art = NSImageView()
        art.image = cover ?? NSImage(systemSymbolName: kind == .achievements ? "trophy.fill" : "network",
                                     accessibilityDescription: nil)
        art.contentTintColor = .controlAccentColor
        art.imageScaling = .scaleProportionallyUpOrDown
        art.symbolConfiguration = .init(pointSize: 28, weight: .regular)
        art.wantsLayer = true
        art.layer?.cornerRadius = 10
        art.layer?.cornerCurve = .continuous
        art.layer?.masksToBounds = true
        let heading = NSTextField(labelWithString: kind.rawValue)
        heading.font = .systemFont(ofSize: 22, weight: .bold)
        heading.lineBreakMode = .byTruncatingTail
        heading.toolTip = gameName
        heading.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let subtitle = NSTextField(labelWithString: gameName)
        subtitle.toolTip = gameName
        subtitle.lineBreakMode = .byTruncatingTail
        subtitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        subtitle.textColor = .secondaryLabelColor
        let text = NSStackView(views: [heading, subtitle])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 3
        let header = NSStackView(views: [art, text])
        header.spacing = 16
        header.alignment = .centerY
        let separator = NSBox()
        separator.boxType = .separator
        cancel.title = "Cancel"
        cancel.target = self
        cancel.action = #selector(close)
        cancel.keyEquivalent = "\u{1b}"
        save.title = "Save"
        save.target = self
        save.action = #selector(apply)
        save.isEnabled = false
        save.keyEquivalent = "\r"
        for button in [cancel, save] {
            button.applyCapsuleStyle()
            button.controlSize = .large
            button.widthAnchor.constraint(greaterThanOrEqualToConstant: 88).isActive = true
        }
        let actions = NSStackView(views: [cancel, save])
        actions.spacing = 10
        column.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(column)
        for child in [header, content, separator, actions] {
            child.translatesAutoresizingMaskIntoConstraints = false
            column.addSubview(child)
        }
        let preferred = column.widthAnchor.constraint(equalTo: root.widthAnchor, constant: -48)
        preferred.priority = .init(490)
        NSLayoutConstraint.activate([
            column.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            column.topAnchor.constraint(equalTo: root.topAnchor, constant: 18),
            column.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -16),
            column.widthAnchor.constraint(lessThanOrEqualToConstant: 650),
            column.widthAnchor.constraint(lessThanOrEqualTo: root.widthAnchor, constant: -32), preferred,
            art.widthAnchor.constraint(equalToConstant: cover == nil ? 44 : 104),
            art.heightAnchor.constraint(equalToConstant: 49),
            header.topAnchor.constraint(equalTo: column.topAnchor),
            header.leadingAnchor.constraint(equalTo: column.leadingAnchor),
            header.trailingAnchor.constraint(lessThanOrEqualTo: column.trailingAnchor),
            content.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 20),
            content.leadingAnchor.constraint(equalTo: column.leadingAnchor),
            content.trailingAnchor.constraint(equalTo: column.trailingAnchor),
            content.bottomAnchor.constraint(equalTo: separator.topAnchor, constant: -14),
            separator.heightAnchor.constraint(equalToConstant: 1),
            separator.leadingAnchor.constraint(equalTo: column.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: column.trailingAnchor),
            separator.bottomAnchor.constraint(equalTo: actions.topAnchor, constant: -14),
            actions.trailingAnchor.constraint(equalTo: column.trailingAnchor),
            actions.bottomAnchor.constraint(equalTo: column.bottomAnchor)
        ])
    }

    private func show(_ page: NSView, saveAction: (() -> Void)? = nil) {
        _ = view
        commit = saveAction
        save.isHidden = saveAction == nil
        save.isEnabled = saveAction != nil
        cancel.title = saveAction == nil ? "Close" : "Cancel"
        content.subviews.forEach { $0.removeFromSuperview() }
        page.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(page)
        NSLayoutConstraint.activate([
            page.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            page.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            page.topAnchor.constraint(equalTo: content.topAnchor),
            page.bottomAnchor.constraint(equalTo: content.bottomAnchor)
        ])
    }

    func showStatus(_ text: String, busy: Bool = false) {
        let page = NSView()
        let label = NSTextField(wrappingLabelWithString: text)
        label.textColor = .secondaryLabelColor
        label.alignment = .center
        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.isDisplayedWhenStopped = false
        if busy { spinner.startAnimation(nil) }
        let stack = NSStackView(views: [spinner, label])
        stack.orientation = .vertical
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        page.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: page.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: page.centerYAnchor),
            stack.widthAnchor.constraint(lessThanOrEqualTo: page.widthAnchor, constant: -24)
        ])
        show(page)
    }

    func showPicker(_ picker: AchievementPicker, save: @escaping () -> Void) {
        self.picker = picker
        show(picker.view, saveAction: save)
    }

    func showOptions(_ rows: [SettingRow], save: @escaping () -> Void) {
        let scroll = makeScrollView()
        scroll.automaticallyAdjustsContentInsets = false
        let document = FlippedDocument()
        scroll.documentView = document
        document.translatesAutoresizingMaskIntoConstraints = false
        let description = NSTextField(wrappingLabelWithString:
            "Routes this game’s Steam session through App ID 480. Changes apply on the next launch. Only one routed game can run at a time.")
        description.font = .systemFont(ofSize: 12)
        description.textColor = .secondaryLabelColor
        let main = SettingsCard(rows: Array(rows.prefix(2)))
        let label = settingsGroupLabel("Restore original App ID")
        let others = SettingsCard(rows: Array(rows.dropFirst(2)))
        let stack = NSStackView(views: [main, description, label, others])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.setCustomSpacing(16, after: description)
        stack.translatesAutoresizingMaskIntoConstraints = false
        document.addSubview(stack)
        NSLayoutConstraint.activate([
            document.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            document.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            document.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            stack.leadingAnchor.constraint(equalTo: document.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: document.trailingAnchor),
            stack.topAnchor.constraint(equalTo: document.topAnchor),
            stack.bottomAnchor.constraint(equalTo: document.bottomAnchor, constant: -12),
            main.widthAnchor.constraint(equalTo: stack.widthAnchor),
            description.widthAnchor.constraint(equalTo: stack.widthAnchor),
            others.widthAnchor.constraint(equalTo: stack.widthAnchor)
        ])
        show(scroll, saveAction: save)
    }

    private final class FlippedDocument: NSView {
        override var isFlipped: Bool { true }
    }

    override func cancelOperation(_ sender: Any?) { close() }

    override func viewDidDisappear() {
        super.viewDidDisappear()
        discard()
    }

    func discard() {
        loading?.cancel()
        loading = nil
        commit = nil
        picker = nil
    }

    @objc func close() {
        discard()
        onClose?()
    }

    @objc private func apply() {
        guard let action = commit else { return }
        close()
        action()
    }
}
