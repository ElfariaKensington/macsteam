import AppKit
import ImageIO

// Artwork lives in the store client's disk cache. Only visible tiles keep decoded images.
final class LibraryArtwork: NSView {
    private let picture = CALayer()
    private let placeholder = NSImageView()
    private var request: Task<Void, Never>?
    private var currentID: Int?
    private var fallback: NSImage?
    private var loaded = false

    init(radius: CGFloat) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = radius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor(srgbRed: 0.16, green: 0.22, blue: 0.32, alpha: 1).cgColor
        picture.contentsGravity = .resizeAspectFill
        layer?.addSublayer(picture)
        placeholder.image = NSImage(systemSymbolName: "gamecontroller", accessibilityDescription: nil)
        placeholder.symbolConfiguration = .init(pointSize: 28, weight: .medium)
        placeholder.contentTintColor = .white.withAlphaComponent(0.65)
        addSubview(placeholder)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        picture.frame = bounds
        CATransaction.commit()
        placeholder.frame = bounds
    }

    func display(_ id: Int, hero: Bool, header: NSImage?) {
        if currentID != id {
            request?.cancel()
            currentID = id
            loaded = false
            fallback = nil
            picture.contents = nil
            placeholder.isHidden = false
            request = Task { [weak self] in
                guard let image = await SteamStoreClient.shared.libraryArt(id, hero: hero),
                      !Task.isCancelled, let self, self.currentID == id else { return }
                self.loaded = true
                self.picture.contentsGravity = .resizeAspectFill
                self.picture.contents = image
                self.placeholder.isHidden = true
            }
        }
        if !loaded, let header, fallback !== header {
            fallback = header
            picture.contentsGravity = hero ? .resizeAspectFill : .resizeAspect
            picture.contents = header.cgImage(forProposedRect: nil, context: nil, hints: nil)
            placeholder.isHidden = true
        }
    }

    func replaceHero(_ image: CGImage?, transition: CATransition?) {
        if let transition { picture.add(transition, forKey: "heroDissolve") }
        picture.contentsGravity = .resizeAspectFill
        picture.contents = image
        placeholder.isHidden = image != nil
    }

    func cancel() {
        request?.cancel()
        currentID = nil
    }
}

private extension SteamStoreClient {
    func libraryArt(_ id: Int, hero: Bool) async -> CGImage? {
        let info = await resolve(appIDs: [id])[id]
        let file = hero ? "library_hero.jpg" : "library_600x900.jpg"
        let path = (hero ? info?.heroPath : info?.coverPath) ?? file
        let root = "https://shared.fastly.steamstatic.com/store_item_assets/steam/apps/\(id)/"
        var candidates = path == file ? [file] : [path, file]
        if hero { candidates.append("header.jpg") }
        for name in candidates {
            guard !Task.isCancelled else { break }
            guard let data = await imageData(for: root + name), !Task.isCancelled,
                  let source = CGImageSourceCreateWithData(data as CFData, nil) else { continue }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: hero ? 2400 : 480
            ]
            if let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                return image
            }
        }
        return nil
    }
}

@MainActor
protocol HoverPoster: AnyObject {
    var coverFrame: NSRect { get }
    func setHovered(_ active: Bool)
}

// Layout and cell reuse can generate enter events without any pointer movement.
// Only a real mouse move may reveal a poster action.
final class PosterCollectionView: NSCollectionView {
    private weak var hovered: HoverPoster?
    var onPreviewChanged: ((Int) -> Void)?
    private var previewTask: Task<Void, Never>?

    override init(frame: NSRect) {
        super.init(frame: frame)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .mouseMoved,
            .mouseEnteredAndExited, .inVisibleRect], owner: self))
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        clearHover()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        if let window {
            NotificationCenter.default.addObserver(self, selector: #selector(clearHover),
                                                   name: NSWindow.didResignKeyNotification, object: window)
        }
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard visibleRect.contains(point), let path = indexPathForItem(at: point),
              let item = item(at: path), let poster = item as? HoverPoster,
              poster.coverFrame.contains(item.view.convert(point, from: self)) else {
            clearHover()
            return
        }
        showHover(on: poster, at: path.item)
    }

    func showHover(on poster: HoverPoster?, at index: Int? = nil) {
        if let poster, hovered === poster { return }
        previewTask?.cancel()
        previewTask = nil
        hovered?.setHovered(false)
        hovered = poster
        hovered?.setHovered(true)
        guard let poster, let index else { return }
        // Ignore brief crossings without delaying the action overlay.
        previewTask = Task { [weak self, weak poster] in
            do { try await Task.sleep(for: .milliseconds(90)) } catch { return }
            guard let self, let poster, self.hovered === poster else { return }
            self.onPreviewChanged?(index)
        }
    }

    @objc func clearHover() { showHover(on: nil) }
    override func mouseExited(with event: NSEvent) { clearHover() }
    override func reloadData() {
        clearHover()
        super.reloadData()
    }
}

private final class PosterView: NSView {
    override var isFlipped: Bool { true }
}

private final class GalleryActionRow: NSButton {
    var destructive = false
    private var area: NSTrackingArea?
    private var hovered = false { didSet { needsDisplay = true } }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let tracking = NSTrackingArea(rect: .zero, options: [.inVisibleRect, .activeAlways, .mouseEnteredAndExited], owner: self)
        addTrackingArea(tracking)
        area = tracking
    }
    override func mouseEntered(with event: NSEvent) { hovered = true }
    override func mouseExited(with event: NSEvent) { hovered = false }

    override func draw(_ dirtyRect: NSRect) {
        let accent: NSColor = destructive ? .systemRed : .controlAccentColor
        let active = isEnabled && (hovered || isHighlighted)
        if active {
            accent.withAlphaComponent(isHighlighted ? 0.24 : 0.14).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()
        }
        let color: NSColor = isEnabled ? (destructive ? .systemRed : .labelColor) : .disabledControlTextColor
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
            .applying(.init(paletteColors: [isEnabled ? accent : color]))
        if let icon = image?.withSymbolConfiguration(config) {
            let size = icon.size
            icon.draw(in: NSRect(x: 21 - size.width / 2, y: bounds.midY - size.height / 2,
                                 width: size.width, height: size.height),
                      from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        let text = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: color
        ])
        text.draw(at: NSPoint(x: 40, y: round(bounds.midY - text.size().height / 2)))
    }
}

final class GalleryActionsController: NSViewController {
    private weak var list: AppCardListView?
    private let appID: Int
    weak var popover: NSPopover?

    init(list: AppCardListView, appID: Int) {
        self.list = list
        self.appID = appID
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 226, height: 260))
        let name = NSTextField(labelWithString: list?.displayName(for: appID) ?? "")
        name.font = .systemFont(ofSize: 13, weight: .semibold)
        name.textColor = .secondaryLabelColor
        name.lineBreakMode = .byTruncatingTail
        name.frame = NSRect(x: 17, y: 229, width: 192, height: 18)
        root.addSubview(name)
        let divider = NSBox(frame: NSRect(x: 16, y: 115, width: 194, height: 1))
        divider.boxType = .separator
        root.addSubview(divider)
        let actions = [("Display achievements", "trophy"), ("OnlineFix", "network"),
                       ("Fix the game", "cross.case"), ("Copy AppID", "doc.on.doc"),
                       ("View in Store", "bag"), ("Remove", "trash")]
        for (index, action) in actions.enumerated() {
            let button = GalleryActionRow(title: action.0, target: self, action: #selector(choose(_:)))
            button.tag = index
            button.image = NSImage(systemSymbolName: action.1, accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 15, weight: .medium))
            button.isBordered = false
            button.setAccessibilityLabel(action.0)
            button.frame = NSRect(x: 8, y: 190 - index * 34 - (index >= 3 ? 12 : 0), width: 210, height: 34)
            button.destructive = index == 5
            button.isEnabled = index >= 2 || ((1...0xffffff).contains(appID) && appID != 480)
            root.addSubview(button)
        }
        view = root
    }

    @objc private func choose(_ sender: NSButton) {
        popover?.close()
        switch sender.tag {
        case 0: list?.onEdit?(appID, .achievements)
        case 1: list?.onEdit?(appID, .onlineFix)
        case 2: list?.onFixes?(appID)
        case 3: list?.copyAppID(appID)
        case 4: list?.viewInStore(appID)
        case 5: list?.removeGame(appID)
        default: break
        }
    }
}

private final class PosterItem: NSCollectionViewItem, HoverPoster {
    var coverFrame: NSRect { cover.frame }
    private let cover = LibraryArtwork(radius: 12)
    private let label = NSTextField(labelWithString: "")
    private let subtitle = NSTextField(labelWithString: "")
    var onSelect: ((Int) -> Void)?
    private let actionButton = NSButton(frame: .zero)
    private let shade = NSView()
    private let tile = PosterView()
    private weak var list: AppCardListView?
    private var popover: NSPopover?
    private var pointerInside = false
    private var showingActions = false
    private(set) var id: Int?
    override var isSelected: Bool {
        didSet {
            label.font = .systemFont(ofSize: 13, weight: isSelected ? .bold : .semibold)
        }
    }
    override func loadView() {
        view = tile
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        subtitle.font = .systemFont(ofSize: 12)
        subtitle.textColor = .secondaryLabelColor
        label.lineBreakMode = .byTruncatingTail
        shade.wantsLayer = true
        shade.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.32).cgColor
        shade.layer?.cornerRadius = 12
        shade.layer?.cornerCurve = .continuous
        shade.isHidden = true
        actionButton.title = ""
        actionButton.isBordered = false
        actionButton.isTransparent = true
        actionButton.target = self
        actionButton.action = #selector(showActions)
        [cover, shade, label, subtitle, actionButton].forEach { tile.addSubview($0) }
    }

    func setHovered(_ inside: Bool) {
        pointerInside = inside
        updateActionsVisibility()
    }

    private func updateActionsVisibility() {
        let active = pointerInside || popover != nil
        guard showingActions != active else { return }
        showingActions = active
        shade.isHidden = !active
        guard active else { return }
        shade.alphaValue = 0
        NSAnimationContext.runAnimationGroup { context in
            context.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.14
            shade.animator().alphaValue = 1
        }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        let w = view.bounds.width, h = max(0, view.bounds.height - 49)
        cover.frame = NSRect(x: 0, y: 0, width: w, height: h)
        shade.frame = cover.frame
        label.frame = NSRect(x: -1, y: h + 9, width: w + 2, height: 18)
        actionButton.frame = tile.bounds
        subtitle.frame = NSRect(x: -1, y: h + 28, width: w, height: 17)
    }

    func configure(_ node: AppNode, list: AppCardListView) {
        let appID = node.appID
        if id != appID { popover?.close() }
        id = appID
        self.list = list
        label.stringValue = list.displayName(for: appID)
        tile.toolTip = label.stringValue
        tile.setAccessibilityLabel(label.stringValue)
        actionButton.setAccessibilityLabel("Actions for " + label.stringValue)
        subtitle.stringValue = node.dlc.isEmpty ? "App ID \(appID)" : "\(node.dlc.count) DLC"
        cover.display(appID, hero: false, header: list.image(for: appID))
    }

    @objc private func showActions() {
        guard let id, let list, popover?.isShown != true else { return }
        onSelect?(id)
        let panel = NSPopover()
        let content = GalleryActionsController(list: list, appID: id)
        content.popover = panel
        panel.contentViewController = content
        panel.behavior = .transient
        panel.delegate = self
        popover = panel
        updateActionsVisibility()
        panel.show(relativeTo: tile.visibleRect, of: tile, preferredEdge: .maxX)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        popover?.close()
        popover = nil
        setHovered(false)
        cover.cancel()
        id = nil
    }
}

extension PosterItem: NSPopoverDelegate {
    func popoverDidClose(_ notification: Notification) {
        guard notification.object as? NSPopover === popover else { return }
        popover = nil
        updateActionsVisibility()
    }
}

final class GalleryHeader: NSView {
    static func height(for width: CGFloat) -> CGFloat {
        min(345, max(214, round(width * 0.365)))
    }
    private var storeMode = false

    override var isFlipped: Bool { true }
    private let banner = LibraryArtwork(radius: 0)
    private var heroRequest: Task<Void, Never>?
    private var requestedID: Int?
    private var presentedID: Int?
    private var loadedHeroID: Int?
    private var pendingCaption: (() -> Void)?
    var loadHero: @MainActor (Int) async -> CGImage? = { await SteamStoreClient.shared.libraryArt($0, hero: true) }
    private static let heroes: NSCache<NSNumber, CGImage> = {
        let cache = NSCache<NSNumber, CGImage>()
        cache.totalCostLimit = 48 * 1024 * 1024
        cache.countLimit = 8
        return cache
    }()
    private var backdrop: NSView?
    private let shade = CAGradientLayer()
    private let title = NSTextField(labelWithString: "")
    private let details = NSTextField(labelWithString: "")
    private let heading = NSTextField(labelWithString: "")
    private let showAll = NSButton()
    private var arrows: [NSButton] = []
    private var shortcuts: [NSButton] = []
    private weak var list: AppCardListView?
    private var appID: Int?
    private var countTask: Task<Void, Never>?
    private var achievementCount: Int?
    private var metadata = ""
    var leading: CGFloat = 0
    var heroHeight: CGFloat = 0
    var onStep: ((Int) -> Void)?
    var onAll: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        if #available(macOS 26, *) {
            let extensionView = NSBackgroundExtensionView()
            extensionView.automaticallyPlacesContentView = false
            extensionView.contentView = banner
            addSubview(extensionView)
            backdrop = extensionView
        } else {
            addSubview(banner)
        }
        banner.layer?.addSublayer(shade)
        title.wantsLayer = true
        details.wantsLayer = true
        title.textColor = .white
        title.lineBreakMode = .byTruncatingTail
        details.textColor = .white
        details.font = .systemFont(ofSize: 13, weight: .medium)
        details.lineBreakMode = .byTruncatingTail
        heading.font = .systemFont(ofSize: 20, weight: .bold)
        showAll.isBordered = false
        showAll.contentTintColor = .controlAccentColor
        showAll.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)
        showAll.imagePosition = .imageTrailing
        showAll.target = self
        showAll.action = #selector(toggleAll)
        [title, details, heading, showAll].forEach { addSubview($0) }
        for delta in [-1, 1] {
            let label = delta < 0 ? "Previous game" : "Next game"
            let symbol = delta < 0 ? "chevron.left" : "chevron.right"
            let b = NSButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: label)!,
                             target: self, action: #selector(step(_:)))
            if #available(macOS 26, *) { b.bezelStyle = .glass }
            else { b.bezelStyle = .rounded }
            b.appearance = NSAppearance(named: .darkAqua)
            b.controlSize = .large
            b.tag = delta
            b.toolTip = label
            addSubview(b)
            arrows.append(b)
        }
        for (i, pair) in [("trophy", "Achievements"), ("network", "OnlineFix"), ("cross.case", "Game Fixes")].enumerated() {
            let b = NSButton(image: NSImage(systemSymbolName: pair.0, accessibilityDescription: pair.1)!,
                             target: self, action: #selector(openAction(_:)))
            b.bezelStyle = .rounded
            if #available(macOS 26, *) { b.bezelStyle = .glass }
            b.appearance = NSAppearance(named: .darkAqua)
            b.controlSize = .large
            b.tag = i
            b.toolTip = pair.1
            addSubview(b)
            shortcuts.append(b)
        }
        updateShade()
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateShade()
    }

    private func updateShade() {
        let edge = NSColor.black.withAlphaComponent(0.76).cgColor
        shade.colors = [edge, NSColor.clear.cgColor, NSColor.clear.cgColor, edge]
        shade.locations = [0, 0.45, 0.64, 1]
    }

    func arrange(flow: NSCollectionViewFlowLayout, width w: CGFloat, left: CGFloat,
                 topInset: CGFloat, artwork: Bool) {
        let available = max(1, w - left - 56)
        let columns = max(1, floor((available + 16) / 155))
        let width = floor((available - 16 * (columns - 1)) / columns)
        let height = !artwork ? 0 : GalleryHeader.height(for: w - left)
        let top = height > 0 ? height + 65 : topInset + 65
        self.leading = left
        self.heroHeight = height
        self.frame = NSRect(x: 0, y: 0, width: w, height: top)
        self.needsLayout = true
        let size = NSSize(width: max(1, width), height: ceil(width * 1.5) + 49)
        if flow.itemSize != size || flow.sectionInset.left != left + 28 || flow.sectionInset.top != top {
            flow.itemSize = size
            flow.minimumInteritemSpacing = 16
            flow.minimumLineSpacing = 24
            flow.sectionInset = NSEdgeInsets(top: top, left: left + 28, bottom: 28, right: 28)
            flow.invalidateLayout()
        }
    }

    // Keep the current artwork and controls together until the next image is ready.
    private func present(_ id: Int, fallback: NSImage?, caption: @escaping () -> Void) {
        if requestedID == id {
            if presentedID == id { caption() }
            else { pendingCaption = caption }
            return
        }
        heroRequest?.cancel()
        requestedID = id
        pendingCaption = caption
        if loadedHeroID == id {
            pendingCaption = nil
            caption()
            return
        }
        if presentedID == nil {
            caption()
            pendingCaption = nil
            presentedID = id
        }
        if let cached = Self.heroes.object(forKey: NSNumber(value: id)) {
            commitHero(cached, id: id)
            return
        }
        let load = loadHero
        heroRequest = Task { [weak self] in
            let image = await load(id)
            guard !Task.isCancelled, let self, self.requestedID == id else { return }
            if let image {
                Self.heroes.setObject(image, forKey: NSNumber(value: id), cost: image.bytesPerRow * image.height)
            }
            self.commitHero(image ?? fallback?.cgImage(forProposedRect: nil, context: nil, hints: nil), id: id)
        }
    }

    private func commitHero(_ image: CGImage?, id: Int) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        var transition: CATransition?
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.38
            fade.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 0, 0.18, 1)
            transition = fade
            if presentedID != id {
                title.layer?.add(fade, forKey: "heroDissolve")
                details.layer?.add(fade, forKey: "heroDissolve")
            }
        }
        loadedHeroID = id
        banner.replaceHero(image, transition: transition)
        presentedID = id
        pendingCaption?()
        pendingCaption = nil
        needsLayout = true
        CATransaction.commit()
    }

    func updateStore(id: Int, name: String, bannerCount: Int, all: Bool, searching: Bool) {
        storeMode = true
        let hide = all || searching
        [backdrop ?? banner, title, details].forEach { $0.isHidden = hide }
        heading.stringValue = searching ? "Search Results" : all ? "All Games" : "Featured Games"
        showAll.title = all ? "Featured" : "Show All"
        showAll.isHidden = searching
        arrows.forEach { $0.isHidden = hide || bannerCount < 2 }
        if !hide {
            present(id, fallback: nil) { [weak self] in
                self?.title.stringValue = name
                self?.details.stringValue = "App ID \(id)"
            }
        }
        needsLayout = true
    }

    func update(_ game: AppNode?, list: AppCardListView, count: Int, all: Bool, searching: Bool) {
        let hide = game == nil || searching || all
        [backdrop ?? banner, title, details].forEach { $0.isHidden = hide }
        arrows.forEach { $0.isHidden = hide || count < 2 }
        heading.stringValue = searching ? "Search Results" : all ? "All Games" : "Recently Added"
        showAll.title = all ? "Featured" : "Show All"
        showAll.isHidden = searching
        if let game, !hide {
            let id = game.appID
            present(id, fallback: list.image(for: id)) { [weak self, weak list] in
                guard let self, let list else { return }
                self.applyCaption(game, list: list)
            }
        }
        needsLayout = true
    }

    private func applyCaption(_ game: AppNode, list: AppCardListView) {
        let id = game.appID
        title.stringValue = list.displayName(for: id)
        title.toolTip = title.stringValue
        self.list = list
        metadata = "App ID \(id)" + (game.dlc.isEmpty ? "" : "   ·   \(game.dlc.count) DLC")
        if id != appID {
            countTask?.cancel()
            appID = id
            achievementCount = nil
            countTask = Task { [weak self] in
                let count = await Task.detached(priority: .utility) {
                    try? AchievementCatalog.load(appID: id).count
                }.value
                guard !Task.isCancelled, let self, self.appID == id else { return }
                self.achievementCount = count
                self.updateDetails()
            }
        }
        updateDetails()
    }

    private func updateDetails() {
        details.stringValue = metadata + (achievementCount.map { "   ·   \($0) achievements" } ?? "")
    }

    override func layout() {
        super.layout()
        let left = leading + 28, right = bounds.width - 28
        let h = heroHeight, w = max(1, right - left - 110)
        let showShortcuts = !storeMode && w >= 400 && !(backdrop ?? banner).isHidden
        for (i, b) in shortcuts.enumerated() {
            b.isHidden = !showShortcuts || (i < 2 && (appID == 480 || !(1...0xffffff).contains(appID ?? 0)))
            b.frame = NSRect(x: right - 236 + CGFloat(i) * 44, y: h - 61, width: 40, height: 38)
        }
        backdrop?.frame = NSRect(x: 0, y: 0, width: bounds.width, height: h)
        banner.frame = NSRect(x: leading, y: 0, width: max(1, bounds.width - leading), height: h)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shade.frame = banner.bounds
        CATransaction.commit()
        title.font = .systemFont(ofSize: w < 390 ? 26 : 34, weight: .bold)
        title.frame = NSRect(x: left - 2, y: h - (w < 390 ? 81 : 91), width: w, height: 44)
        details.frame = NSRect(x: left - 1, y: h - 42, width: showShortcuts ? w - 145 : w, height: 20)
        for (i, button) in arrows.enumerated() {
            button.frame = NSRect(x: right - 90 + CGFloat(i) * 48, y: h - 61, width: 44, height: 38)
        }
        heading.frame = NSRect(x: left - 2, y: bounds.height - 44, width: w, height: 27)
        showAll.frame = NSRect(x: right - 84, y: bounds.height - 43, width: 88, height: 25)
    }

    @objc private func step(_ sender: NSButton) { onStep?(sender.tag) }
    @objc private func toggleAll() { onAll?() }
    @objc private func openAction(_ sender: NSButton) {
        guard let appID else { return }
        switch sender.tag {
        case 0: list?.onEdit?(appID, .achievements)
        case 1: list?.onEdit?(appID, .onlineFix)
        case 2: list?.onFixes?(appID)
        default: break
        }
    }
}

final class LibraryGallery: NSView, NSCollectionViewDataSource, NSCollectionViewDelegate {
    private let grid = PosterCollectionView(frame: .zero)
    private let flow = NSCollectionViewFlowLayout()
    private let scroll = makeScrollView()
    private let header = GalleryHeader()
    private let empty = NSTextField(labelWithString: "")
    private let list: AppCardListView
    private let reuse = NSUserInterfaceItemIdentifier("LibraryPoster")
    private var games: [AppNode] = []
    private var all = false
    private var query = ""
    private var lastBannerID: Int?
    private(set) var currentID: Int?
    var onArtwork: ((Bool) -> Void)?
    var hasArtwork: Bool { !all && query.isEmpty && !games.isEmpty }
    var leadingInset: CGFloat = 0 { didSet { if oldValue != leadingInset { needsLayout = true } } }
    var topInset: CGFloat = 0 { didSet { if oldValue != topInset { needsLayout = true } } }

    init(list: AppCardListView) {
        self.list = list
        super.init(frame: .zero)
        grid.collectionViewLayout = flow
        grid.backgroundColors = [.clear]
        grid.isSelectable = true
        grid.register(PosterItem.self, forItemWithIdentifier: reuse)
        grid.dataSource = self
        grid.delegate = self
        grid.onPreviewChanged = { [weak self] index in
            guard let self, self.hasArtwork, self.games.indices.contains(index) else { return }
            self.lastBannerID = self.games[index].appID
            self.renderBanner()
        }
        scroll.automaticallyAdjustsContentInsets = false
        scroll.documentView = grid
        addSubview(scroll)
        grid.addSubview(header)
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(grid, selector: #selector(PosterCollectionView.clearHover),
                                               name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        empty.font = .systemFont(ofSize: 17, weight: .semibold)
        empty.textColor = .secondaryLabelColor
        empty.alignment = .center
        addSubview(empty)
        header.onStep = { [weak self] in self?.step($0) }
        header.onAll = { [weak self] in
            guard let self else { return }
            self.grid.clearHover()
            self.all.toggle()
            self.updateHeader()
            self.scroll.contentView.scroll(to: .zero)
        }
        reload()
    }
    required init?(coder: NSCoder) { fatalError() }

    func reload(search: String? = nil) {
        if let search { query = search.trimmingCharacters(in: .whitespacesAndNewlines) }
        games = Array(list.filteredGames.reversed())
        if !games.contains(where: { $0.appID == currentID }) { currentID = games.first?.appID }
        empty.stringValue = query.isEmpty ? "Import a game to get started." : "No matching games"
        empty.isHidden = !games.isEmpty
        header.isHidden = games.isEmpty
        grid.reloadData()
        updateHeader()
        if search != nil { scroll.contentView.scroll(to: .zero) }
    }

    func metadataChanged(_ id: Int) {
        if !query.isEmpty, games.map(\.appID) != list.filteredGames.reversed().map(\.appID) {
            reload()
            return
        }
        if bannerGame?.appID == id { renderBanner() }
        for case let item as PosterItem in grid.visibleItems() where item.id == id {
            if let game = games.first(where: { $0.appID == id }) { item.configure(game, list: list) }
        }
    }

    func select(_ id: Int) {
        guard let i = games.firstIndex(where: { $0.appID == id }) else { return }
        lastBannerID = id
        currentID = id
        grid.selectionIndexPaths = [IndexPath(item: i, section: 0)]
        updateHeader()
    }
    private func step(_ delta: Int) {
        guard !games.isEmpty else { return }
        let index = games.firstIndex { $0.appID == (lastBannerID ?? currentID) } ?? 0
        select(games[(index + delta + games.count) % games.count].appID)
    }
    private func updateHeader() {
        onArtwork?(hasArtwork)
        renderBanner()
        needsLayout = true
    }

    private var bannerGame: AppNode? {
        if let lastBannerID, let game = games.first(where: { $0.appID == lastBannerID }) { return game }
        return games.first { $0.appID == currentID }
    }

    private func renderBanner() {
        header.update(bannerGame, list: list, count: games.count, all: all, searching: !query.isEmpty)
    }

    override func layout() {
        super.layout()
        scroll.frame = bounds
        let safe: NSEdgeInsets?
        if #available(macOS 26, *) { safe = superview?.safeAreaInsets } else { safe = nil }
        let w = scroll.contentSize.width, left = safe?.left ?? leadingInset
        header.arrange(flow: flow, width: w, left: left, topInset: safe?.top ?? topInset, artwork: hasArtwork)
        empty.frame = NSRect(x: left, y: bounds.midY - 15, width: w - left, height: 30)
    }

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        games.count
    }
    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: reuse, for: indexPath) as! PosterItem
        item.onSelect = { [weak self] in self?.select($0) }
        item.configure(games[indexPath.item], list: list)
        return item
    }
    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        guard let i = indexPaths.first?.item, games.indices.contains(i) else { return }
        lastBannerID = games[i].appID
        currentID = games[i].appID
        updateHeader()
    }
}
