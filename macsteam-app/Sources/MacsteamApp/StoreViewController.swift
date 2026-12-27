import AppKit

final class StoreViewController: NSViewController {
    private let luaToolsVC: GamesViewController
    private let hubcapVC: HubcapViewController
    var onProviderChanged: (() -> Void)?
    var onArtwork: ((Bool) -> Void)?
    var search: NSSearchToolbarItem {
        LuaProvider.current == .luaTools ? luaToolsVC.search : hubcapVC.search
    }
    var leadingInset: CGFloat = 0 {
        didSet {
            guard oldValue != leadingInset else { return }
            shown?.view.additionalSafeAreaInsets.left = leadingInset
            activeGrid?.needsLayout = true
        }
    }
    func animateLeadingInset(to targetWidth: CGFloat) {
        leadingInset = targetWidth
        activeGrid?.animateLeadingInset(to: targetWidth)
    }
    func updateAnimatingLeading(_ width: CGFloat) {
        activeGrid?.updateAnimatingLeading(width)
    }
    func drawToolbarBackdrop(in context: CGContext, chrome: NSView, crop: NSRect, scale: CGFloat) -> Bool {
        activeGrid?.drawToolbarBackdrop(in: context, chrome: chrome, crop: crop, scale: scale) ?? false
    }
    private weak var activeGrid: StorePosterGrid?
    private var shown: NSViewController?
    private var observer: NSObjectProtocol?

    init(luaTools: GamesViewController, hubcap: HubcapViewController) {
        self.luaToolsVC = luaTools
        self.hubcapVC = hubcap
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = NSView()
        view = root
        addChild(luaToolsVC)
        addChild(hubcapVC)
        observer = NotificationCenter.default.addObserver(
            forName: LuaProvider.didChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncWithProvider() }
        }
        syncWithProvider()
    }

    func reloadFromStore() {
        luaToolsVC.reloadFromStore()
        if hubcapVC.isViewLoaded { hubcapVC.refreshInstalledState() }
    }

    private func syncWithProvider() {
        let provider = LuaProvider.current
        let next: NSViewController = provider == .luaTools ? luaToolsVC : hubcapVC
        guard next !== shown else { return }
        if shown != nil { view.animatePageChange() }
        shown?.view.removeFromSuperview()
        shown = next
        let content = view
        next.view.translatesAutoresizingMaskIntoConstraints = false
        let grid = provider == .luaTools ? luaToolsVC.posters! : hubcapVC.posters!
        activeGrid = grid
        next.view.additionalSafeAreaInsets.left = leadingInset
        grid.insets = { [weak self] in NSEdgeInsets(top: 52, left: self?.leadingInset ?? 0, bottom: 0, right: 0) }
        grid.onArtwork = { [weak self, weak next] visible in
            guard let self, self.shown === next else { return }
            self.onArtwork?(visible)
        }
        content.addSubview(next.view)
        NSLayoutConstraint.activate([
            next.view.topAnchor.constraint(equalTo: content.topAnchor),
            next.view.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            next.view.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            next.view.bottomAnchor.constraint(equalTo: content.bottomAnchor),
        ])
        onProviderChanged?()
    }
}

final class CatalogEmptyState: NSStackView {
    private let symbolView = NSImageView()
    private let title = NSTextField(labelWithString: "")
    private let message = NSTextField(wrappingLabelWithString: "")

    init(symbol: String, prompt: String, hint: String) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        orientation = .vertical
        alignment = .centerX
        spacing = 6
        symbolView.symbolConfiguration = .init(pointSize: 40, weight: .regular)
        symbolView.contentTintColor = .controlAccentColor
        symbolView.setAccessibilityElement(false)
        title.font = .systemFont(ofSize: 19, weight: .bold)
        title.lineBreakMode = .byTruncatingTail
        message.font = .systemFont(ofSize: 13)
        message.textColor = .secondaryLabelColor
        message.maximumNumberOfLines = 3
        for label in [title, message] {
            label.alignment = .center
            label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        [symbolView, title, message].forEach { addArrangedSubview($0) }
        setCustomSpacing(13, after: symbolView)
        message.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
        title.widthAnchor.constraint(lessThanOrEqualTo: widthAnchor).isActive = true
        configure(symbol: symbol, prompt: prompt, hint: hint)
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(symbol: String, prompt: String, hint: String) {
        symbolView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        title.stringValue = prompt
        message.stringValue = hint
        message.toolTip = hint
        message.isHidden = hint.isEmpty
    }
}

// Offset counts server rows, including duplicates and non-app results.
// Keep existing indices stable so an in-progress click cannot change its target.
struct StoreCatalog<Item: Identifiable> {
    private(set) var items: [Item]
    private var seen: Set<Item.ID>
    private(set) var offset = 0
    private(set) var hasMore = true

    init(seed: [Item] = []) {
        items = seed
        seen = Set(seed.map(\.id))
    }

    @discardableResult
    mutating func append(_ page: [Item], consumed: Int, more: Bool) -> Range<Int> {
        let start = items.count
        for item in page where seen.insert(item.id).inserted { items.append(item) }
        offset += consumed
        hasMore = more && consumed > 0 && items.count > start
        return start..<items.count
    }
}

// Catalogs page independently. Only materialize a poster and its action for visible games.
final class StorePosterGrid: ElasticScrollView, NSCollectionViewDataSource, NSCollectionViewDelegate {
    struct Game {
        let id: Int?
        let name: String
        let detail: String
        let actionTitle: String
        let enabled: Bool
        let complete: Bool
        var adding = false
        let action: () -> Void
    }

    private let header = GalleryHeader()
    var hasCatalog = true {
        didSet {
            header.hasCatalog = hasCatalog
            needsLayout = true
        }
    }
    private var all = false
    private var featuredIndex = 0
    private var searching = false
    var insets: () -> NSEdgeInsets = { NSEdgeInsets() }
    var onArtwork: ((Bool) -> Void)?
    var onNearEnd: (() -> Void)?
    private var hasArtwork: Bool { !all && !searching }
    private var bannerCount: Int { count() > 0 ? count() : GamesViewController.featured.count }
    private var emptyCenter: NSLayoutConstraint?
    private let collection = PosterCollectionView(frame: .zero)
    private let flow = NSCollectionViewFlowLayout()
    private let posterReuseID = NSUserInterfaceItemIdentifier("StorePoster")
    private let count: () -> Int
    private let entry: (Int) -> Game?

    init(count: @escaping () -> Int, entry: @escaping (Int) -> Game?) {
        self.count = count
        self.entry = entry
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        drawsBackground = false
        automaticallyAdjustsContentInsets = false
        borderType = .noBorder
        hasVerticalScroller = true
        autohidesScrollers = true
        flow.minimumInteritemSpacing = 16
        flow.minimumLineSpacing = 24
        flow.sectionInset = NSEdgeInsets(top: 6, left: 0, bottom: 18, right: 0)
        flow.itemSize = NSSize(width: 136, height: 253)
        collection.collectionViewLayout = flow
        collection.backgroundColors = [.textBackgroundColor]
        collection.register(StorePoster.self, forItemWithIdentifier: posterReuseID)
        collection.dataSource = self
        collection.delegate = self
        collection.onPreviewChanged = { [weak self] index in
            guard let self, self.hasArtwork, index < self.count(), self.entry(index)?.id != nil else { return }
            self.featuredIndex = index
            self.updateHeader()
        }
        documentView = collection
        collection.addSubview(header)
        header.onAll = { [weak self] in
            guard let self else { return }
            self.collection.clearHover()
            self.all.toggle()
            self.updateHeader()
            self.scrollImmediately(to: .zero)
        }
        header.onStep = { [weak self] delta in
            guard let self, self.bannerCount > 0 else { return }
            self.featuredIndex = (self.featuredIndex + delta + self.bannerCount) % self.bannerCount
            self.updateHeader()
        }
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(collection, selector: #selector(PosterCollectionView.clearHover),
                                               name: NSView.boundsDidChangeNotification, object: contentView)
        NotificationCenter.default.addObserver(self, selector: #selector(updateArtworkVisibility),
                                               name: NSView.boundsDidChangeNotification, object: contentView)
    }
    required init?(coder: NSCoder) { fatalError() }

    func mount(in root: NSView, empty: CatalogEmptyState, footer: NSStackView) {
        root.wantsLayer = true
        (root.window?.effectiveAppearance ?? NSApp.effectiveAppearance).performAsCurrentDrawingAppearance {
            root.layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
        }
        [self, empty, footer].forEach { root.addSubview($0) }
        let center = empty.centerYAnchor.constraint(equalTo: centerYAnchor)
        emptyCenter = center
        NSLayoutConstraint.activate([
            topAnchor.constraint(equalTo: root.topAnchor),
            leadingAnchor.constraint(equalTo: root.leadingAnchor),
            trailingAnchor.constraint(equalTo: root.trailingAnchor),
            bottomAnchor.constraint(equalTo: footer.topAnchor, constant: -8),
            footer.leadingAnchor.constraint(equalTo: root.safeAreaLayoutGuide.leadingAnchor, constant: 28),
            footer.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -28),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -12),
            empty.centerXAnchor.constraint(equalTo: root.safeAreaLayoutGuide.centerXAnchor),
            empty.widthAnchor.constraint(equalTo: root.safeAreaLayoutGuide.widthAnchor, constant: -56),
            center
        ])
        updateHeader()
    }

    func beginSearch(_ query: String) {
        collection.clearHover()
        searching = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        featuredIndex = 0
        scrollImmediately(to: .zero)
        updateHeader()
    }

    private func updateHeader() {
        if featuredIndex >= bannerCount { featuredIndex = 0 }
        let game = count() > 0 ? entry(featuredIndex) : nil
        let picks = GamesViewController.featured
        let fallback = picks[featuredIndex % picks.count]
        header.updateStore(id: game?.id ?? fallback.id, name: game?.name ?? fallback.name,
                           bannerCount: bannerCount,
                           all: all, searching: searching)
        needsLayout = true
    }

    @objc private func updateArtworkVisibility() {
        guard window != nil else { return }
        let visible = hasArtwork && contentView.bounds.minY < header.heroHeight
        onArtwork?(visible)

        let viewport = contentView.bounds
        guard !isHiddenOrHasHiddenAncestor, viewport.height > 0, count() > 0,
              collection.frame.height > 0 else { return }
        let lookahead = max(viewport.height, 2 * (flow.itemSize.height + flow.minimumLineSpacing))
        if collection.frame.height - viewport.maxY <= lookahead { onNearEnd?() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            self.superview?.layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            self.superview?.layer?.backgroundColor = NSColor.textBackgroundColor.cgColor
        }
    }

    func animateLeadingInset(to targetWidth: CGFloat) {
        let w = contentSize.width
        guard w > 0 else { return }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            header.arrange(flow: flow, width: w, left: targetWidth, topInset: 52, artwork: hasArtwork)
            return
        }
        let available = max(1, w - targetWidth - 56)
        let columns = max(1, floor((available + 16) / 155))
        let width = floor((available - 16 * (columns - 1)) / columns)
        let height = !hasArtwork ? 0 : GalleryHeader.height(for: w)
        let top = height > 0 ? height + 65 : 52 + 65
        let size = NSSize(width: max(1, width), height: ceil(width * 1.5) + 49)
        flow.itemSize = size
        flow.minimumInteritemSpacing = 16
        flow.minimumLineSpacing = 24
        flow.sectionInset = NSEdgeInsets(top: top, left: targetWidth + 28, bottom: 28, right: 28)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.30
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1, 0.36, 1)
            context.allowsImplicitAnimation = true
            collection.animator().performBatchUpdates(nil)
        }
    }

    func updateAnimatingLeading(_ width: CGFloat) {
        header.updateLeadingOnly(width)
    }

    func drawToolbarBackdrop(in context: CGContext, chrome: NSView, crop: NSRect, scale: CGFloat) -> Bool {
        guard window === chrome.window, !isHiddenOrHasHiddenAncestor else { return false }
        let headerRect = chrome.convert(header.bounds, from: header)
        if headerRect.intersects(crop) {
            if header.showsHero {
                let bannerFrame = chrome.convert(NSRect(x: 0, y: 0, width: header.bounds.width, height: header.heroHeight), from: header)
                if bannerFrame.intersects(crop) {
                    let dest = NSRect(x: bannerFrame.minX, y: crop.height - bannerFrame.maxY, width: bannerFrame.width, height: bannerFrame.height)
                    _ = header.drawHeroBackdrop(in: context, rect: dest, scale: scale)
                }
            }
            header.drawSectionBarBackdrop(in: context, chrome: chrome, crop: crop)
        }
        for case let item as StorePoster in collection.visibleItems() {
            let rect = chrome.convert(item.view.bounds, from: item.view)
            guard rect.intersects(crop) else { continue }
            let dest = NSRect(x: rect.minX, y: crop.height - rect.maxY, width: rect.width, height: rect.height)
            _ = item.sample(in: context, at: dest, scale: scale)
        }
        return true
    }

    override func layout() {
        super.layout()
        let w = contentSize.width
        guard w > 0 else { return }
        let safe = insets()
        header.arrange(flow: flow, width: w, left: safe.left, topInset: safe.top, artwork: hasArtwork)
        emptyCenter?.constant = hasCatalog ? header.frame.height / 2 : header.heroHeight / 2 + 18
        updateArtworkVisibility()
    }

    func reloadData() { collection.reloadData(); updateHeader() }

    func appendItems(_ indices: Range<Int>) {
        guard !indices.isEmpty else { return }
        let paths = Set(indices.map { IndexPath(item: $0, section: 0) })
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            collection.insertItems(at: paths)
        }
        needsLayout = true
    }

    // Keep the cover and scroll position intact while the action changes.
    func refreshActions() {
        for case let item as StorePoster in collection.visibleItems() {
            guard let index = collection.indexPath(for: item)?.item, index < count(),
                  let game = entry(index) else { continue }
            item.updateAction(game)
        }
        collection.syncHoverCursor()
    }

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        count()
    }

    func collectionView(_ collectionView: NSCollectionView,
                        itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: posterReuseID, for: indexPath) as! StorePoster
        if let game = entry(indexPath.item) { item.show(game) }
        return item
    }

    func collectionView(_ collectionView: NSCollectionView, didEndDisplaying item: NSCollectionViewItem,
                        forRepresentedObjectAt indexPath: IndexPath) {
        (item as? StorePoster)?.stopLoading()
    }
}

final class PosterActionButton: NSButton {
    var posterCursor: NSCursor? { isEnabled ? .pointingHand : nil }
    var isShowingOverlay: Bool { tint.opacity > 0 }
    private var pointerInside = false
    private var trackingPress = false
    private var gameID: Int?
    private var adding = false
    private var releaseGen: UInt64 = 0
    private let glass = GlassSurface(frame: .zero)
    weak var artwork: LibraryArtwork?
    private let tint = CALayer()
    private var spinner: CAShapeLayer?

    override init(frame: NSRect) {
        super.init(frame: frame)
        title = ""
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        focusRingType = .none
        glass.kind = 8
        glass.autoresizingMask = []
        addSubview(glass)
        glass.layer?.zPosition = 1
        tint.backgroundColor = NSColor.black.withAlphaComponent(0.32).cgColor
        layer?.addSublayer(tint)
        resetForReuse()
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(_ game: StorePosterGrid.Game) {
        let enabled = game.enabled && !game.adding
        let glyph = enabled ? (game.complete ? "-" : "+") : ""
        if trackingPress && (game.id != gameID || glyph != glass.label) { cancelOperation(nil) }
        gameID = game.id
        isEnabled = enabled
        glass.label = glyph
        let label = (game.adding ? "Adding" : game.actionTitle) + " " + game.name
        setAccessibilityLabel(label)
        toolTip = label
        if adding != game.adding {
            adding = game.adding
            updateSpinner()
        }
        setHovered(pointerInside)
        if isShowingOverlay { glass.paint() }
    }

    private func updateSpinner() {
        spinner?.removeFromSuperlayer()
        spinner = nil
        guard adding else { return }
        let mark = CAShapeLayer()
        mark.bounds = CGRect(x: 0, y: 0, width: 52, height: 52)
        mark.position = CGPoint(x: 34, y: 34)
        let path = CGMutablePath()
        path.addArc(center: CGPoint(x: 26, y: 26), radius: 12, startAngle: 0,
                    endAngle: .pi * 1.5, clockwise: false)
        mark.path = path
        mark.fillColor = nil
        mark.strokeColor = NSColor.white.cgColor
        mark.lineWidth = 3
        mark.lineCap = .round
        glass.layer?.addSublayer(mark)
        spinner = mark
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = 0
        spin.toValue = 2 * Double.pi
        spin.duration = 0.8
        spin.repeatCount = .infinity
        mark.add(spin, forKey: "adding")
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tint.frame = bounds
        if isShowingOverlay { updateGlass() }
        CATransaction.commit()
    }

    private func updateGlass() {
        let frame = NSRect(x:bounds.midX-34,y:bounds.midY-34,width:68,height:68)
        glass.frame = frame
        if let artwork {
            glass.texture = GlassSurface.sample(artwork,rect:frame,scale:window?.backingScaleFactor ?? 1)
        }
        glass.anchor = bounds.offsetBy(dx:-frame.minX,dy:-frame.minY)
        glass.paint()
    }
    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        setHovered(true)
        window?.makeFirstResponder(self)
        trackingPress = true
        glass.input(event, 1)
    }

    override func mouseDragged(with event: NSEvent) {
        if trackingPress { glass.input(event, 0) }
    }

    override func mouseUp(with event: NSEvent) {
        guard trackingPress else { return }
        trackingPress = false
        let inside = bounds.contains(convert(event.locationInWindow, from: nil))
        let clicked = glass.input(event, 2) > 0
        setHovered(inside)
        if clicked && inside && isEnabled { sendAction(action, to: target) }
    }

    override func cancelOperation(_ sender: Any?) {
        guard trackingPress else { return }
        trackingPress = false
        glass.input(nil, 3)
        setHovered(false)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        if let window {
            NotificationCenter.default.addObserver(self, selector: #selector(cancelOperation(_:)),
                                                   name: NSWindow.didResignKeyNotification, object: window)
        } else {
            trackingPress = false
        }
    }

    private func animateScale(to target: CGFloat, spring: Bool) {
        guard let surface = glass.layer else { return }
        let key = "transform.scale"
        let from = surface.presentation()?.value(forKeyPath: key) ?? (spring ? 0.76 : 1)
        surface.removeAnimation(forKey: "posterScale")
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let animation: CABasicAnimation
        if spring {
            let bounce = CASpringAnimation(keyPath: key)
            bounce.mass = 1
            bounce.stiffness = 440
            bounce.damping = 28
            bounce.duration = bounce.settlingDuration
            animation = bounce
        } else {
            animation = CABasicAnimation(keyPath: key)
            animation.duration = 0.11
            animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        }
        animation.fromValue = from
        animation.toValue = target
        surface.add(animation, forKey: "posterScale")
    }

    func setHovered(_ requested: Bool) {
        pointerInside = requested
        let visible = adding || ((requested || trackingPress) && isEnabled)
        let opacity: Float = visible ? 1 : 0
        guard tint.opacity != opacity else { return }
        releaseGen &+= 1
        let gen = releaseGen
        let motion = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        artwork?.actionVisible = visible
        if visible { updateGlass() }
        for part in [tint, glass.layer].compactMap({ $0 }) {
            let start = part.presentation()?.opacity ?? part.opacity
            part.removeAnimation(forKey: "posterFade")
            part.opacity = opacity
            if motion {
                let fade = CABasicAnimation(keyPath: "opacity")
                fade.fromValue = start
                fade.toValue = opacity
                fade.duration = visible ? 0.16 : 0.11
                fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
                part.add(fade, forKey: "posterFade")
            }
        }
        animateScale(to: visible ? 1 : 0.76, spring: visible)
        CATransaction.commit()
        if !visible {
            if !motion || window == nil {
                releaseGlassIfHidden()
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.13) { [weak self] in
                    guard let self, self.releaseGen == gen else { return }
                    self.releaseGlassIfHidden()
                }
            }
        }
    }

    func releaseGlassIfHidden() {
        guard !isShowingOverlay else { return }
        glass.releaseResources()
        if glass.frame != .zero { glass.frame = .zero }
    }

    func resetForReuse() {
        releaseGen &+= 1
        pointerInside = false
        adding = false
        trackingPress = false
        gameID = nil
        artwork?.actionVisible = false
        isEnabled = false
        updateSpinner()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tint.removeAllAnimations()
        glass.layer?.removeAllAnimations()
        glass.layer?.opacity = 0
        glass.releaseResources()
        if glass.frame != .zero { glass.frame = .zero }
        tint.opacity = 0
        CATransaction.commit()
    }
}

private final class StorePoster: NSCollectionViewItem, HoverPoster {
    var coverFrame: NSRect { overlay.frame }
    var hoverCursor: NSCursor? { overlay.posterCursor }
    func setHovered(_ active: Bool) { overlay.setHovered(active) }
    private final class Tile: NSView {
        override var isFlipped: Bool { true }
    }
    private let artwork = LibraryArtwork(radius: 12)
    private let name = NSTextField(labelWithString: "")
    private let details = NSTextField(labelWithString: "")
    private let overlay = PosterActionButton(frame: .zero)
    private var invoke: (() -> Void)?

    override func loadView() {
        view = Tile()
        name.font = .systemFont(ofSize: 13, weight: .semibold)
        details.font = .systemFont(ofSize: 12)
        details.textColor = .secondaryLabelColor
        for field in [name, details] {
            field.maximumNumberOfLines = 1
            field.lineBreakMode = .byTruncatingTail
        }
        overlay.artwork = artwork
        overlay.target = self
        overlay.action = #selector(performAction)
        [artwork, name, details, overlay].forEach { view.addSubview($0) }
        NotificationCenter.default.addObserver(self, selector: #selector(coverChanged),
                                               name: GlassChromeView.posterChanged, object: artwork)
    }

    @objc private func coverChanged() {
        if overlay.isShowingOverlay { overlay.needsLayout = true }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        let w = view.bounds.width, h = max(0, view.bounds.height - 49)
        artwork.frame = NSRect(x: 0, y: 0, width: w, height: h)
        overlay.frame = artwork.frame
        name.frame = NSRect(x: -1, y: h + 9, width: w + 2, height: 18)
        details.frame = NSRect(x: -1, y: h + 28, width: w + 2, height: 17)
    }

    private var sampleKeyID: Int = 0
    func sample(in context: CGContext, at rect: NSRect, scale: CGFloat) -> Bool {
        guard rect.width > 0, rect.height > 0 else { return false }
        let dim: CGFloat = overlay.isShowingOverlay ? 0.32 : 0
        return PosterBackdropCache.drawTile(
            in: context,
            dest: rect,
            scale: scale,
            appearance: view.effectiveAppearance,
            cacheID: sampleKeyID > 0 ? sampleKeyID : nil,
            cover: artwork.currentCGImage,
            aspectFill: artwork.hasFullCover,
            dimAlpha: dim,
            title: name.stringValue,
            titleBold: false,
            subtitle: details.stringValue
        )
    }

    func show(_ game: StorePosterGrid.Game) {
        _ = view
        sampleKeyID = game.id ?? 0
        name.stringValue = game.name
        if let id = game.id, id > 0 {
            artwork.display(id, hero: false, header: nil)
        } else {
            artwork.clearCover()
        }
        updateAction(game)
    }

    func updateAction(_ game: StorePosterGrid.Game) {
        details.stringValue = game.actionTitle == "No manifest" ? game.actionTitle : game.detail
        view.toolTip = game.name + "\n" + game.detail
        overlay.configure(game)
        invoke = game.action
    }

    func stopLoading() {
        overlay.cancelOperation(nil)
        artwork.clearCover()
        overlay.releaseGlassIfHidden()
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        overlay.resetForReuse()
        stopLoading()
        invoke = nil
    }

    @objc private func performAction() { invoke?() }
}
