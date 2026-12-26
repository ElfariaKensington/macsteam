import AppKit
import CloudRedirectKit

// Values match the Cloud Saves row and its five shortcuts in GlassChrome.
enum CloudSection: Int, CaseIterable {
    case storage = 2, library, backups, sync, pins, migration

    var title: String {
        switch self {
        case .storage: "Cloud Saves"
        case .library: "Game Saves"
        case .backups: "Backups"
        case .sync: "Sync Settings"
        case .pins: "Manifest Pins"
        case .migration: "Transfers"
        }
    }
}

enum CloudTool: Equatable {
    case transfer
    case files(Int, String)

    var title: String {
        switch self {
        case .transfer: "Transfer Saves"
        case .files(let id, _): id == 760 ? "Steam Community Files" : "Cloud Files"
        }
    }

    var subtitle: String {
        switch self {
        case .transfer: "Original files stay on the source."
        case .files(let id, let name): name.isEmpty || name == "App \(id)" ? "App \(id)" : "\(name) · App \(id)"
        }
    }
}

/// A single task stays attached to the initiating window. The list beneath
/// stays in place and the sheet owns its selection, progress and pagination.
@MainActor final class CloudToolSheet: NSViewController {
    let content: CloudSavesViewController
    let tool: CloudTool
    private let done = GlassButton()

    init(tool: CloudTool, backend: BackendStore, autoLoad: Bool = true) {
        self.tool = tool
        content = CloudSavesViewController(backend: backend, autoLoad: autoLoad, tool: tool)
        super.init(nibName: nil, bundle: nil)
        addChild(content)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 580, height: 460))
        let icon = NSImageView()
        let symbol = tool == .transfer ? "arrow.left.arrow.right" : "icloud"
        icon.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        icon.symbolConfiguration = .init(pointSize: 25, weight: .medium)
        icon.contentTintColor = .controlAccentColor
        icon.setAccessibilityElement(false)
        let title = NSTextField(labelWithString: tool.title)
        title.font = .systemFont(ofSize: 21, weight: .bold)
        let subtitle = NSTextField(labelWithString: tool.subtitle)
        subtitle.textColor = .secondaryLabelColor
        subtitle.lineBreakMode = .byTruncatingTail
        subtitle.toolTip = tool.subtitle
        subtitle.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let labels = NSStackView(views: [title, subtitle])
        labels.orientation = .vertical
        labels.alignment = .leading
        labels.spacing = 2
        done.title = "Done"
        done.identifier = .init("cloud.done")
        done.target = self
        done.action = #selector(finish)
        done.keyEquivalent = "\u{1b}"
        done.applyCapsuleStyle()
        done.setContentCompressionResistancePriority(.required, for: .horizontal)
        let header = NSStackView(views: [icon, labels])
        header.alignment = .centerY
        header.spacing = 14
        header.setVisibilityPriority(.mustHold, for: labels)
        content.onBusyChange = { [weak self] busy in
            self?.done.isEnabled = !busy
            if !busy { self?.fitTransferResults() }
        }
        content.onFinish = { [weak self] in self?.finish() }
        let body = content.view
        for child in [body, header, done] {
            child.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(child)
        }
        NSLayoutConstraint.activate([
            header.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 24),
            header.trailingAnchor.constraint(lessThanOrEqualTo: done.leadingAnchor, constant: -12),
            done.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -24),
            done.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            header.topAnchor.constraint(equalTo: view.topAnchor, constant: 21),
            done.widthAnchor.constraint(greaterThanOrEqualToConstant: 72),
            body.topAnchor.constraint(equalTo: header.bottomAnchor, constant: -6),
            body.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            body.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            body.bottomAnchor.constraint(equalTo: view.bottomAnchor)
        ])
    }

    private func fitTransferResults() {
        guard tool == .transfer, content.scannedSource != nil, !content.backend.migrationApps.isEmpty,
              let sheet = view.window, let parent = sheet.sheetParent else { return }
        let height = min(534, max(330, parent.contentLayoutRect.height - 48))
        guard height > sheet.frame.height else { return }
        var frame = sheet.frame
        frame.origin.y += frame.height - height
        frame.size.height = height
        sheet.setFrame(frame, display: true, animate: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    func attach(to window: NSWindow, onClose: @escaping @MainActor () -> Void) {
        let available = window.contentLayoutRect.size
        let size = NSSize(width: min(580, max(460, available.width - 36)),
                          height: min(tool == .transfer ? 330 : 494, max(330, available.height - 48)))
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: size),
                            styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.title = tool.title
        view.frame.size = size
        panel.contentViewController = self
        panel.setContentSize(size)
        window.beginSheet(panel) { _ in onClose() }
    }

    @objc func finish() {
        guard !content.busy, let sheet = view.window, let parent = sheet.sheetParent,
              sheet.attachedSheet == nil else { return }
        parent.endSheet(sheet)
    }

    override func cancelOperation(_ sender: Any?) { finish() }
}

extension CloudSavesViewController {
    func openTool(_ tool: CloudTool) {
        guard self.tool == nil, !busy, let window = view.window, window.attachedSheet == nil else { return }
        let sheet = CloudToolSheet(tool: tool, backend: backend)
        let previousProvider = backend.currentProvider
        let sender = window.firstResponder as? NSControl
        sheet.attach(to: window) { [weak self, weak sender] in
            guard let self else { return }
            if self.backend.currentProvider != previousProvider {
                self.resetConnection()
                self.render()
            } else if let sender, sender.window === self.view.window {
                sender.window?.makeFirstResponder(sender)
            }
        }
    }
}
