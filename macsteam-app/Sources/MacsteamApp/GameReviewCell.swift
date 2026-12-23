// Import review game row
import AppKit

final class GameReviewCell: NSTableCellView {
    static let artInset: CGFloat = 12
    static let artAspect: CGFloat = 460.0 / 215.0

    static func reuseID(for rowHeight: CGFloat) -> NSUserInterfaceItemIdentifier {
        NSUserInterfaceItemIdentifier("GameReviewCell-\(Int(rowHeight))")
    }

    private let tileHeight: CGFloat
    private let tileWidth: CGFloat

    private let tile = NSView()
    private let glyph = NSImageView()
    private let artView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let summaryLabel = NSTextField(labelWithString: "")
    private let markerLabel = NSTextField(labelWithString: "")

    private let removeButton = GlassButton()
    private let markerIcon = NSImageView()
    var onRemove: (() -> Void)?

    init(identifier: NSUserInterfaceItemIdentifier, rowHeight: CGFloat) {
        self.tileHeight = rowHeight - 2 * Self.artInset
        self.tileWidth = (self.tileHeight * Self.artAspect).rounded()
        super.init(frame: .zero)
        self.identifier = identifier
        build()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func build() {
        tile.wantsLayer = true
        tile.layer?.cornerRadius = 9
        tile.layer?.masksToBounds = true
        tile.translatesAutoresizingMaskIntoConstraints = false
        tile.setContentHuggingPriority(.required, for: .horizontal)

        glyph.image = NSImage(systemSymbolName: "shippingbox", accessibilityDescription: nil)
        glyph.symbolConfiguration = .init(pointSize: 18, weight: .regular)
        glyph.contentTintColor = Colors.secondaryText
        glyph.translatesAutoresizingMaskIntoConstraints = false
        glyph.setAccessibilityElement(false)

        artView.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        artView.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
        artView.imageScaling = .scaleProportionallyUpOrDown
        artView.translatesAutoresizingMaskIntoConstraints = false
        artView.isHidden = true
        artView.setAccessibilityElement(false)

        titleLabel.font = .systemFont(ofSize: 15, weight: .semibold)
        titleLabel.textColor = .labelColor
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        summaryLabel.font = Typography.body
        summaryLabel.textColor = Colors.secondaryText
        summaryLabel.lineBreakMode = .byTruncatingTail
        summaryLabel.translatesAutoresizingMaskIntoConstraints = false

        markerLabel.font = .systemFont(ofSize: 13, weight: .medium)
        markerLabel.textColor = Colors.secondaryText
        markerLabel.alignment = .right
        markerLabel.translatesAutoresizingMaskIntoConstraints = false
        markerLabel.setContentHuggingPriority(.required, for: .horizontal)
        markerLabel.setContentCompressionResistancePriority(.required, for: .horizontal)

        removeButton.isBordered = false
        removeButton.bezelStyle = .regularSquare
        removeButton.imagePosition = .imageOnly
        removeButton.symbolName = "xmark"
        removeButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: "Remove game")
        removeButton.symbolConfiguration = .init(pointSize: 15, weight: .regular)
        removeButton.contentTintColor = Colors.quiet
        removeButton.target = self
        removeButton.action = #selector(removeClicked)
        removeButton.translatesAutoresizingMaskIntoConstraints = false
        removeButton.setContentHuggingPriority(.required, for: .horizontal)
        removeButton.toolTip = "Remove game from the review"
        removeButton.setAccessibilityLabel("Remove game")

        let text = NSStackView(views: [titleLabel, summaryLabel])
        text.orientation = .vertical
        text.alignment = .leading
        text.spacing = 4
        text.translatesAutoresizingMaskIntoConstraints = false

        tile.addSubview(glyph)
        tile.addSubview(artView)
        addSubview(tile)
        addSubview(text)
        markerIcon.translatesAutoresizingMaskIntoConstraints = false
        markerIcon.symbolConfiguration = .init(pointSize: 14, weight: .regular)
        markerIcon.setAccessibilityElement(false)
        addSubview(markerIcon)
        addSubview(markerLabel)
        addSubview(removeButton)

        let preferredWidth = tile.widthAnchor.constraint(equalToConstant: tileWidth)
        preferredWidth.priority = .init(999)
        for label in [titleLabel, summaryLabel] {
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            label.widthAnchor.constraint(lessThanOrEqualTo: text.widthAnchor).isActive = true
        }
        let divider = NSBox()
        divider.boxType = .separator
        divider.translatesAutoresizingMaskIntoConstraints = false
        addSubview(divider)
        NSLayoutConstraint.activate([
            divider.heightAnchor.constraint(equalToConstant: 1),
            divider.leadingAnchor.constraint(equalTo: text.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: trailingAnchor),
            divider.bottomAnchor.constraint(equalTo: bottomAnchor),
            tile.leadingAnchor.constraint(equalTo: leadingAnchor),
            tile.centerYAnchor.constraint(equalTo: centerYAnchor),
            preferredWidth,
            tile.heightAnchor.constraint(lessThanOrEqualTo: heightAnchor, constant: -8),
            tile.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor, multiplier: 0.31),
            tile.heightAnchor.constraint(equalTo: tile.widthAnchor, multiplier: 1 / Self.artAspect),

            glyph.centerXAnchor.constraint(equalTo: tile.centerXAnchor),
            glyph.centerYAnchor.constraint(equalTo: tile.centerYAnchor),

            artView.leadingAnchor.constraint(equalTo: tile.leadingAnchor),
            artView.trailingAnchor.constraint(equalTo: tile.trailingAnchor),
            artView.topAnchor.constraint(equalTo: tile.topAnchor),
            artView.bottomAnchor.constraint(equalTo: tile.bottomAnchor),

            text.leadingAnchor.constraint(equalTo: tile.trailingAnchor, constant: 14),
            text.centerYAnchor.constraint(equalTo: centerYAnchor),
            text.trailingAnchor.constraint(equalTo: markerIcon.leadingAnchor, constant: -10),
            markerIcon.trailingAnchor.constraint(equalTo: markerLabel.leadingAnchor, constant: -6),
            markerIcon.centerYAnchor.constraint(equalTo: centerYAnchor),

            removeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -4),
            removeButton.centerYAnchor.constraint(equalTo: centerYAnchor),

            markerLabel.trailingAnchor.constraint(equalTo: removeButton.leadingAnchor, constant: -22),
            markerLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])

        applyTileColor()
    }

    private func applyTileColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance { [weak self] in
            self?.tile.layer?.backgroundColor = NSColor.quaternaryLabelColor.cgColor
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyTileColor()
    }

    func configure(appID: Int?,
                   title: String,
                   summary: String,
                   importable: Bool,
                   cachedName: String?,
                   cachedImage: NSImage?) {
        setArt(cachedImage)

        let shown = (cachedName?.isEmpty == false) ? cachedName! : title
        titleLabel.stringValue = shown
        titleLabel.textColor = importable ? .labelColor : .secondaryLabelColor
        glyph.contentTintColor = importable ? Colors.secondaryText : Colors.quiet
        summaryLabel.stringValue = summary

        titleLabel.toolTip = shown
        summaryLabel.toolTip = summary
        markerLabel.stringValue = importable ? "Ready" : "Skipped"
        markerLabel.textColor = importable ? .labelColor : .secondaryLabelColor
        markerIcon.image = NSImage(systemSymbolName: importable ? "checkmark.circle.fill" : "exclamationmark.triangle.fill",
                                   accessibilityDescription: nil)
        markerIcon.contentTintColor = importable ? .systemGreen : .systemOrange

        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(importable ? "\(shown). \(summary)." : "\(shown). \(summary). Can’t import.")
    }

    func setName(_ name: String) {
        guard !name.isEmpty else { return }
        titleLabel.stringValue = name
        titleLabel.toolTip = name
        setAccessibilityLabel("\(name). \(summaryLabel.stringValue). \(markerLabel.stringValue).")
    }

    func setArt(_ image: NSImage?) {
        artView.image = image
        artView.isHidden = (image == nil)
        glyph.isHidden = (image != nil)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        setArt(nil)
        onRemove = nil
    }

    @objc private func removeClicked() {
        onRemove?()
    }
}
