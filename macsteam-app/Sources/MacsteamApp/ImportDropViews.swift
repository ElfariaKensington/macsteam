// Import drop targets and delete-key table
import AppKit

@MainActor
final class DeletingTableView: NSTableView {
    var onDeleteKey: (() -> Void)?

    override func keyDown(with event: NSEvent) {
        if deleteKeyCodes.contains(event.keyCode) { onDeleteKey?(); return }
        super.keyDown(with: event)
    }
}

@MainActor
private func draggedImportURLs(in sender: NSDraggingInfo) -> [URL] {
    let urls = sender.draggingPasteboard.readObjects(
        forClasses: [NSURL.self],
        options: [.urlReadingFileURLsOnly: true]) as? [URL]
    return urls?.filter {
        ["zip", "lua"].contains($0.pathExtension.lowercased()) || $0.hasDirectoryPath
    } ?? []
}

class ImportDropView: NSView {
    var onDrop: (([URL]) -> Void)?
    var isEnabled = true

    var isTargeted = false

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard isEnabled, !draggedImportURLs(in: sender).isEmpty else { return [] }
        isTargeted = true
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        isTargeted = false
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        isTargeted = false
        let sources = draggedImportURLs(in: sender)
        guard isEnabled, !sources.isEmpty else { return false }
        onDrop?(sources)
        return true
    }
}

// MARK: - File picker and drop target

final class DropZoneView: ImportDropView {
    var onActivate: (() -> Void)?

    override var isEnabled: Bool {
        didSet {
            alphaValue = isEnabled ? 1 : 0.5
            if !isEnabled, window?.firstResponder === self { window?.makeFirstResponder(nil) }
        }
    }

    private let glyph = NSImageView()
    private let label = NSTextField(labelWithString: "Drop files here")
    private let hint = NSTextField(wrappingLabelWithString: "ZIP archives, folders, or .lua files")
    private var radius: CGFloat { isCompact ? 18 : 26 }
    private let compactText = NSStackView()
    private let introduction = NSStackView()
    private let formats = NSStackView()
    private var isCompact = false
    private let borderLayer = CAShapeLayer()

    override var isTargeted: Bool { didSet { applyAppearance() } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = radius
        focusRingType = .none

        borderLayer.fillColor = nil
        borderLayer.lineWidth = 1
        borderLayer.lineDashPattern = [6, 4]
        layer?.addSublayer(borderLayer)

        glyph.image = NSImage(systemSymbolName: "tray.and.arrow.down",
                              accessibilityDescription: "Drop files")
        glyph.symbolConfiguration = .init(pointSize: 36, weight: .medium)
        glyph.translatesAutoresizingMaskIntoConstraints = false

        label.font = .systemFont(ofSize: 19, weight: .bold)
        label.lineBreakMode = .byTruncatingTail
        hint.textColor = .secondaryLabelColor
        hint.font = .systemFont(ofSize: 13)
        hint.maximumNumberOfLines = 3
        let text = compactText
        text.addArrangedSubview(label)
        text.addArrangedSubview(hint)
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 7
        text.translatesAutoresizingMaskIntoConstraints = false
        addSubview(glyph)
        addSubview(text)
        let iconInset = glyph.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 32)
        iconInset.priority = .defaultLow
        let gap = text.leadingAnchor.constraint(equalTo: glyph.trailingAnchor, constant: 24)
        gap.priority = .defaultLow
        NSLayoutConstraint.activate([
            iconInset, gap,
            glyph.leadingAnchor.constraint(greaterThanOrEqualTo: leadingAnchor, constant: 14),
            glyph.centerYAnchor.constraint(equalTo: centerYAnchor),
            text.leadingAnchor.constraint(greaterThanOrEqualTo: glyph.trailingAnchor, constant: 12),
            text.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -160),
            text.centerYAnchor.constraint(equalTo: centerYAnchor),
            hint.widthAnchor.constraint(lessThanOrEqualTo: text.widthAnchor),
        ])

        buildIntroduction()
        setCompact(false)
        registerForDraggedTypes([.fileURL])

        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Choose files to import")
        setAccessibilityHelp("Drop ZIP archives, folders, or .lua files here, or activate to browse.")
        glyph.setAccessibilityElement(false)

        applyAppearance()
    }
    required init?(coder: NSCoder) { fatalError() }

    // Reserve the short horizontal layout for a batch already under review.
    func setCompact(_ compact: Bool) {
        isCompact = compact
        glyph.isHidden = !compact
        compactText.isHidden = !compact
        introduction.isHidden = compact
        formats.isHidden = compact
        layer?.cornerRadius = radius
        needsLayout = true
        applyAppearance()
    }

    private func buildIntroduction() {
        let symbol = NSImageView()
        symbol.image = NSImage(systemSymbolName: "tray.and.arrow.down.fill", accessibilityDescription: nil)
        symbol.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 58, weight: .medium)
            .applying(.init(hierarchicalColor: .controlAccentColor))
        symbol.setAccessibilityElement(false)
        let title = NSTextField(labelWithString: "Drop files to import")
        title.font = .systemFont(ofSize: 25, weight: .bold)
        let subtitle = NSTextField(labelWithString: "Review your games before adding them to Apps.")
        subtitle.font = .systemFont(ofSize: 14)
        subtitle.textColor = .secondaryLabelColor
        introduction.orientation = .vertical
        introduction.alignment = .centerX
        introduction.spacing = 7
        for view in [symbol, title, subtitle] as [NSView] { introduction.addArrangedSubview(view) }
        introduction.setCustomSpacing(18, after: symbol)
        introduction.translatesAutoresizingMaskIntoConstraints = false
        addSubview(introduction)

        formats.alignment = .centerY
        formats.spacing = 20
        for (name, text) in [("doc.zipper", "ZIP archives"), ("folder", "Folders"), ("doc.text", "Lua files")] {
            let icon = NSImageView()
            icon.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
            icon.symbolConfiguration = .init(pointSize: 13, weight: .medium)
            icon.contentTintColor = .secondaryLabelColor
            let caption = NSTextField(labelWithString: text)
            caption.font = .systemFont(ofSize: 12, weight: .medium)
            caption.textColor = .secondaryLabelColor
            let pair = NSStackView(views: [icon, caption])
            pair.alignment = .centerY
            pair.spacing = 5
            formats.addArrangedSubview(pair)
        }
        formats.translatesAutoresizingMaskIntoConstraints = false
        addSubview(formats)
        NSLayoutConstraint.activate([
            introduction.centerXAnchor.constraint(equalTo: centerXAnchor),
            introduction.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -46),
            formats.centerXAnchor.constraint(equalTo: centerXAnchor),
            formats.centerYAnchor.constraint(equalTo: centerYAnchor, constant: 108),
        ])
    }

    // MARK: keyboard + focus

    override var acceptsFirstResponder: Bool { isEnabled }
    override var canBecomeKeyView: Bool { isEnabled }

    override func keyDown(with event: NSEvent) {
        let key = event.charactersIgnoringModifiers
        if isEnabled, key == " " || key == "\r" {
            activate()
        } else {
            super.keyDown(with: event)
        }
    }

    override func mouseDown(with event: NSEvent) {
        if isEnabled { activate() } else { super.mouseDown(with: event) }
    }

    override func accessibilityPerformPress() -> Bool {
        guard isEnabled else { return false }
        activate()
        return true
    }

    private func activate() {
        window?.makeFirstResponder(self)
        onActivate?()
    }

    override func layout() {
        super.layout()
        let inset = borderLayer.lineWidth / 2
        let rect = bounds.insetBy(dx: inset, dy: inset)
        borderLayer.frame = bounds
        borderLayer.path = CGPath(roundedRect: rect,
                                  cornerWidth: radius,
                                  cornerHeight: radius,
                                  transform: nil)
    }

    private func applyAppearance() {
        effectiveAppearance.performAsCurrentDrawingAppearance { [self] in
            let accent = NSColor.controlAccentColor
            borderLayer.strokeColor = accent.withAlphaComponent(isTargeted ? 1 : (isCompact ? 0.46 : 0.36)).cgColor
            layer?.backgroundColor = accent.withAlphaComponent(isTargeted ? 0.14 : 0.045).cgColor
            glyph.contentTintColor = accent
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyAppearance()
    }
}

// MARK: - Loaded-state list drop target

final class PaneDropView: ImportDropView {
    override var isTargeted: Bool { didSet { needsDisplay = true } }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = Metrics.cornerRadius
        registerForDraggedTypes([.fileURL])
    }
    required init?(coder: NSCoder) { fatalError() }

    override func updateLayer() {
        let accent = NSColor.controlAccentColor
        layer?.backgroundColor = isTargeted ? accent.withAlphaComponent(0.08).cgColor : NSColor.clear.cgColor
    }
}
