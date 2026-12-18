import AppKit

final class StoreViewController: NSViewController {
    private let luaToolsVC: GamesViewController
    private let hubcapVC: HubcapViewController
    private let providers: [LuaProvider] = [.hubcap, .luaTools]
    let picker = NSSegmentedControl()
    var onProviderChanged: (() -> Void)?
    var onArtwork: ((Bool) -> Void)?
    var search: NSSearchToolbarItem {
        LuaProvider.current == .luaTools ? luaToolsVC.search : hubcapVC.search
    }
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
        picker.segmentCount = providers.count
        for (i, provider) in providers.enumerated() {
            picker.setLabel(provider == .luaTools ? "Lua" : provider.title, forSegment: i)
        }
        picker.segmentStyle = .rounded
        picker.segmentDistribution = .fillEqually
        picker.controlSize = .large
        picker.trackingMode = .selectOne
        picker.target = self
        picker.action = #selector(pickerChanged)
        picker.setAccessibilityLabel("Install source within Steam")
        picker.frame.size = NSSize(width: 176, height: 32)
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

    @objc private func pickerChanged() {
        // The setter posts didChange, which swaps the content.
        LuaProvider.current = providers[picker.selectedSegment]
    }

    private func syncWithProvider() {
        let provider = LuaProvider.current
        picker.selectedSegment = providers.firstIndex(of: provider) ?? 0
        let next: NSViewController = provider == .luaTools ? luaToolsVC : hubcapVC
        guard next !== shown else { return }
        shown?.view.removeFromSuperview()
        shown = next
        let content = view
        next.view.translatesAutoresizingMaskIntoConstraints = false
        let grid = provider == .luaTools ? luaToolsVC.posters! : hubcapVC.posters!
        grid.insets = { [weak self] in
            if #available(macOS 26, *) { return self?.view.superview?.safeAreaInsets ?? NSEdgeInsets() }
            return NSEdgeInsets()
        }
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

// Catalogs page independently. Only materialize a poster and its action for visible games.
final class StorePosterGrid: NSScrollView, NSCollectionViewDataSource, NSCollectionViewDelegate {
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
    private var all = false
    private var featuredIndex = 0
    private var searching = false
    var insets: () -> NSEdgeInsets = { NSEdgeInsets() }
    var onArtwork: ((Bool) -> Void)?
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
        collection.backgroundColors = [.clear]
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
            self.contentView.scroll(to: .zero)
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
        contentView.scroll(to: .zero)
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
    }

    override func layout() {
        super.layout()
        let w = contentSize.width
        guard w > 0 else { return }
        let safe = insets()
        header.arrange(flow: flow, width: w, left: safe.left, topInset: safe.top, artwork: hasArtwork)
        emptyCenter?.constant = header.frame.height / 2
        updateArtworkVisibility()
    }

    func reloadData() { collection.reloadData(); updateHeader() }

    // Keep the cover and scroll position intact while the action changes.
    func refreshActions() {
        for case let item as StorePoster in collection.visibleItems() {
            guard let index = collection.indexPath(for: item)?.item, index < count(),
                  let game = entry(index) else { continue }
            item.updateAction(game)
        }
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
    var posterCursor: NSCursor? { complete || isEnabled ? .pointingHand : nil }
    private var pointerInside = false
    private var complete = false
    private var adding = false
    private let tint = CALayer()
    private let symbol = CALayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        title = ""
        isBordered = false
        wantsLayer = true
        layer?.cornerRadius = 12
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        tint.backgroundColor = NSColor.black.withAlphaComponent(0.32).cgColor
        tint.opacity = 0
        layer?.addSublayer(tint)
        symbol.backgroundColor = NSColor.black.cgColor
        symbol.opacity = 0
        symbol.cornerRadius = 26
        symbol.shadowColor = NSColor.black.cgColor
        symbol.shadowRadius = 5
        symbol.shadowOpacity = 0.55
        symbol.shadowOffset = .zero
        layer?.addSublayer(symbol)
        resetForReuse()
    }
    required init?(coder: NSCoder) { fatalError() }

    func configure(_ game: StorePosterGrid.Game) {
        adding = game.adding
        complete = game.complete && !adding
        isEnabled = game.enabled && !complete && !adding
        let label = (adding ? "Adding" : game.actionTitle) + " " + game.name
        setAccessibilityLabel(label)
        toolTip = label
        symbol.sublayers = nil
        if adding || complete || isEnabled {
            let mark = CAShapeLayer()
            let path = CGMutablePath()
            if adding {
                path.addArc(center: CGPoint(x: 26, y: 26), radius: 12, startAngle: 0,
                            endAngle: .pi * 1.5, clockwise: false)
            } else {
                path.move(to: CGPoint(x: 14, y: 26))
                path.addLine(to: CGPoint(x: 38, y: 26))
                if !complete {
                    path.move(to: CGPoint(x: 26, y: 14))
                    path.addLine(to: CGPoint(x: 26, y: 38))
                }
            }
            mark.frame = CGRect(x: 0, y: 0, width: 52, height: 52)
            mark.path = path
            mark.fillColor = nil
            mark.strokeColor = NSColor.white.cgColor
            mark.lineWidth = adding ? 3 : 4.5
            mark.lineCap = .round
            symbol.addSublayer(mark)
            if adding {
                let spin = CABasicAnimation(keyPath: "transform.rotation.z")
                spin.fromValue = 0
                spin.toValue = 2 * Double.pi
                spin.duration = 0.8
                spin.repeatCount = .infinity
                mark.add(spin, forKey: "adding")
            }
        }
        window?.invalidateCursorRects(for: self)
        setHovered(pointerInside)
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        tint.frame = bounds
        symbol.bounds = NSRect(x: 0, y: 0, width: 52, height: 52)
        symbol.position = CGPoint(x: bounds.midX, y: bounds.midY)
        CATransaction.commit()
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if let posterCursor { addCursorRect(visibleRect, cursor: posterCursor) }
    }

    override func highlight(_ flag: Bool) {
        super.highlight(flag)
        guard isEnabled, pointerInside else { return }
        animateScale(to: flag ? 0.89 : 1, spring: !flag)
    }

    private func animateScale(to target: CGFloat, spring: Bool) {
        let key = "transform.scale"
        let from = (symbol.presentation() ?? symbol).value(forKeyPath: key)
        symbol.removeAnimation(forKey: "posterScale")
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        symbol.setValue(target, forKeyPath: key)
        CATransaction.commit()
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
        symbol.add(animation, forKey: "posterScale")
    }

    func setHovered(_ requested: Bool) {
        pointerInside = requested
        let visible = adding || (requested && (complete || isEnabled))
        let opacity: Float = visible ? 1 : 0
        guard symbol.opacity != opacity else { return }
        let motion = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for part in [tint, symbol] {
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
    }

    func resetForReuse() {
        pointerInside = false
        adding = false
        complete = false
        isEnabled = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        symbol.removeAllAnimations()
        tint.removeAllAnimations()
        symbol.sublayers = nil
        symbol.opacity = 0
        tint.opacity = 0
        symbol.setValue(0.76, forKeyPath: "transform.scale")
        CATransaction.commit()
    }
}

private final class StorePoster: NSCollectionViewItem, HoverPoster {
    var coverFrame: NSRect { overlay.frame }
    func setHovered(_ active: Bool) { overlay.setHovered(active) }
    private final class Tile: NSView {
        override var isFlipped: Bool { true }
    }
    private let artwork = LibraryArtwork(radius: 12)
    private let placeholder = NSImageView()
    private let name = NSTextField(labelWithString: "")
    private let details = NSTextField(labelWithString: "")
    private let overlay = PosterActionButton(frame: .zero)
    private var invoke: (() -> Void)?
    private var load: Task<Void, Never>?

    override func loadView() {
        view = Tile()
        name.font = .systemFont(ofSize: 13, weight: .semibold)
        details.font = .systemFont(ofSize: 12)
        details.textColor = .secondaryLabelColor
        for field in [name, details] {
            field.maximumNumberOfLines = 1
            field.lineBreakMode = .byTruncatingTail
        }
        overlay.target = self
        overlay.action = #selector(performAction)
        placeholder.image = NSImage(systemSymbolName: "gamecontroller", accessibilityDescription: nil)
        placeholder.symbolConfiguration = .init(pointSize: 28, weight: .medium)
        placeholder.contentTintColor = .white.withAlphaComponent(0.65)
        placeholder.wantsLayer = true
        placeholder.layer?.cornerRadius = 12
        placeholder.layer?.cornerCurve = .continuous
        placeholder.layer?.backgroundColor = NSColor(srgbRed: 0.16, green: 0.22, blue: 0.32, alpha: 1).cgColor
        placeholder.setAccessibilityElement(false)
        [placeholder, artwork, name, details, overlay].forEach { view.addSubview($0) }
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        let w = view.bounds.width, h = max(0, view.bounds.height - 49)
        artwork.frame = NSRect(x: 0, y: 0, width: w, height: h)
        placeholder.frame = artwork.frame
        overlay.frame = artwork.frame
        name.frame = NSRect(x: -1, y: h + 9, width: w + 2, height: 18)
        details.frame = NSRect(x: -1, y: h + 28, width: w + 2, height: 17)
    }

    func show(_ game: StorePosterGrid.Game) {
        _ = view
        name.stringValue = game.name
        updateAction(game)
        stopLoading()
        if let id = game.id, id > 0 {
            load = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(90))
                guard !Task.isCancelled, let self else { return }
                self.artwork.display(id, hero: false, header: nil)
                self.placeholder.isHidden = true
                self.artwork.isHidden = false
            }
        }
    }

    func updateAction(_ game: StorePosterGrid.Game) {
        details.stringValue = game.actionTitle == "No manifest" ? game.actionTitle : game.detail
        view.toolTip = game.name + "\n" + game.detail
        overlay.configure(game)
        invoke = game.action
    }

    func stopLoading() {
        load?.cancel()
        artwork.cancel()
        artwork.isHidden = true
        placeholder.isHidden = false
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        overlay.resetForReuse()
        stopLoading()
        invoke = nil
    }

    @objc private func performAction() { invoke?() }
}
