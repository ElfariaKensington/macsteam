// Content and floating window chrome
import AppKit

private final class ToolbarFadeView: NSView {
    let gradient = CAGradientLayer()
    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        gradient.locations = [0, 0.45, 0.75, 1]
        gradient.startPoint = CGPoint(x: 0.5, y: 1)
        gradient.endPoint = CGPoint(x: 0.5, y: 0)
        layer?.addSublayer(gradient)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gradient.frame = bounds
        CATransaction.commit()
    }
}

final class MainViewController: NSViewController {
    let store: ConfigStore

    private let toolbarFadeView = ToolbarFadeView(frame: .zero)
    private var toolbarFade: CAGradientLayer { toolbarFadeView.gradient }
    private let sidebarVC = GlassChromeView(frame: .zero)
    private var detailContainerVC: NSViewController!
    private let importPopover = GlassPopover()
    private var importVC: ImportViewController!
    private var configVC: ConfigViewController!
    private let steamVC = SteamViewController()
    private lazy var cloudVC: CloudSavesViewController = {
        let controller = CloudSavesViewController()
        controller.onSectionChange = { [weak self] section in
            guard let self, self.activeItem == .cloud else { return }
            self.sidebarVC.cloudTab = section.rawValue
            self.view.window?.title = "Cloud Saves"
        }
        detailContainerVC.addChild(controller)
        return controller
    }()
    private var storeVC: StoreViewController!

    private var gallery: LibraryGallery?
    private var list: AppCardListView { configVC.appsCardList }
    private var usingGallery = true
    private var showingApps: Bool { activeItem == .config(.apps) }
    private var tab = 0
    private var showingStore: Bool { showingApps && tab == 1 }
    private var selectedID: Int? { usingGallery ? gallery?.currentID : list.selectedID }
    private var previousIDs: [Int] = []
    private let search = NSSearchToolbarItem(itemIdentifier: .init("apps.search"))
    enum Item: Equatable {
        case steam
        case cloud
        case config(ConfigViewController.Section)
    }

    private var activeItem: Item?

    init(store: ConfigStore) {
        self.store = store
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        importVC = ImportViewController(store: store, onConfigChanged: { [weak self] in
            self?.libraryChanged()
            self?.storeVC.reloadFromStore()
        })
        importPopover.transient = false
        importPopover.onClose = { [weak self] in self?.installToolbar() }
        importVC.onClose = { [weak self] in self?.importPopover.close() }
        configVC = ConfigViewController(store: store)
        let gamesVC = GamesViewController(store: store, onConfigChanged: { [weak self] in
            self?.libraryChanged()
            self?.storeVC.reloadFromStore()
        })
        let hubcapVC = HubcapViewController(store: store, onConfigChanged: { [weak self] in
            self?.libraryChanged()
            self?.storeVC.reloadFromStore()
        })
        storeVC = StoreViewController(luaTools: gamesVC, hubcap: hubcapVC)

        configVC.onHubcapChanged = { [weak hubcapVC] in hubcapVC?.credentialsChanged() }
        storeVC.onProviderChanged = { [weak self] in
            guard let self, self.showingStore else { return }
            self.installToolbar()
        }
        storeVC.onArtwork = { [weak self] visible in
            guard let self, self.showingStore else { return }
            self.sidebarVC.showingArtwork = visible
        }
        detailContainerVC = NSViewController()
        detailContainerVC.view = NSView()
        detailContainerVC.view.wantsLayer = true
        detailContainerVC.addChild(steamVC)
        detailContainerVC.addChild(storeVC)
        detailContainerVC.addChild(configVC)

        view = NSView(frame: NSRect(x: 0, y: 0, width: 1040, height: 666))
        addChild(detailContainerVC)
        view.addSubview(detailContainerVC.view)
        view.addSubview(toolbarFadeView)
        view.addSubview(sidebarVC)
        sidebarVC.onSelect = { [weak self] in self?.show($0) }
        sidebarVC.onResize = { [weak self] in self?.layoutContent() }
        sidebarVC.onSidebarToggle = { [weak self] targetWidth in
            guard let self else { return }
            self.gallery?.animateLeadingInset(to: targetWidth)
            self.storeVC.animateLeadingInset(to: targetWidth)
        }
        sidebarVC.onToggleTheme = { [weak self] in
            guard let self else { return }
            AppAppearance.toggle(window: self.view.window)
            self.layoutContent()
            self.sidebarVC.invalidateBackdrop()
        }
        sidebarVC.onImport = { [weak self] in self?.toggleImport() }
        sidebarVC.onTab = { [weak self] index in
            self?.tab = index
            self?.appsTabChanged()
        }
        sidebarVC.onCloudTab = { [weak self] index in
            guard let self, let section = CloudSection(rawValue: index) else { return }
            self.cloudVC.select(section)
        }
        sidebarVC.onProvider = { [weak self] index in
            if self?.importPopover.isShown == true { self?.importPopover.close() }
            LuaProvider.current = index == 0 ? .hubcap : .luaTools
        }
        sidebarVC.appCount = store.config.topLevelApps.count
        search.searchField.placeholderString = "Search Apps"
        search.searchField.delegate = self
        search.preferredWidthForSearchField = 210
        search.searchField.setAccessibilityLabel("Search Apps")

        layoutContent()
    }

    private func layoutContent() {
        let fullWidth = showingApps && (showingStore || usingGallery)
        let width = fullWidth ? 0 : sidebarVC.sidebarWidth
        let top: CGFloat = fullWidth ? 0 : 52
        if sidebarVC.isSidebarAnimating {
            gallery?.updateAnimatingLeading(sidebarVC.sidebarWidth)
            storeVC.updateAnimatingLeading(sidebarVC.sidebarWidth)
        } else {
            gallery?.leadingInset = sidebarVC.sidebarWidth
            storeVC.leadingInset = sidebarVC.sidebarWidth
        }
        view.layer?.cornerRadius = view.window?.styleMask.contains(.fullScreen) == true ? 0 : 36
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            self.view.layer?.backgroundColor = NSColor.windowBackgroundColor.cgColor
        }
        if sidebarVC.frame != view.bounds {
            sidebarVC.frame = view.bounds
        }
        let detailFrame = NSRect(x: width, y: 0, width: max(0, view.bounds.width - width),
                                 height: max(0, view.bounds.height - top))
        if detailContainerVC.view.frame != detailFrame {
            detailContainerVC.view.frame = detailFrame
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        sidebarVC.posterGallery = showingApps && !showingStore && usingGallery ? gallery : nil
        sidebarVC.storeBackdrop = showingStore ? storeVC : nil
        sidebarVC.toolbarFade = toolbarFade
        toolbarFadeView.isHidden = !fullWidth
        toolbarFade.isHidden = !fullWidth
        let fadeFrame = NSRect(x: 0, y: max(0, view.bounds.height - 116),
                               width: view.bounds.width, height: 116)
        if toolbarFadeView.frame != fadeFrame { toolbarFadeView.frame = fadeFrame }
        toolbarFade.frame = toolbarFadeView.bounds
        CATransaction.commit()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        if activeItem == nil {
            sidebarVC.select(.config(.apps))
        }
    }

    // MARK: - Detail routing

    private func show(_ item: Item) {
        if importPopover.isShown { importPopover.close() }
        activeItem = item
        if !showingApps { sidebarVC.showingArtwork = false }
        let child: NSViewController
        let title: String
        switch item {
        case .cloud:
            child = cloudVC
            sidebarVC.cloudTab = cloudVC.section.rawValue
            title = "Cloud Saves"
        case .steam:
            child = steamVC
            title = "Steam"
            if steamVC.isViewLoaded { steamVC.refresh() }
        case .config(.apps):
            guard showingStore else { showLibrary(); return }
            child = storeVC
            title = "Apps"
        case .config(let section):
            configVC.select(section: section)
            child = configVC
            title = section.title
        }
        view.window?.title = title
        view.window?.subtitle = ""
        swapDetail(to: child.view)
        installToolbar()
    }

    private func swapDetail(to newView: NSView) {
        let host = detailContainerVC.view
        layoutContent()
        let alreadyVisible = newView.superview === host && !newView.isHidden
        guard !alreadyVisible else { return }
        let hadVisible = host.subviews.contains { !$0.isHidden }
        if hadVisible { host.animatePageChange() }
        for sub in host.subviews where sub !== newView { sub.isHidden = true }
        if newView.superview !== host {
            newView.translatesAutoresizingMaskIntoConstraints = false
            host.addSubview(newView)
            NSLayoutConstraint.activate([
                newView.topAnchor.constraint(equalTo: host.topAnchor),
                newView.leadingAnchor.constraint(equalTo: host.leadingAnchor),
                newView.trailingAnchor.constraint(equalTo: host.trailingAnchor),
                newView.bottomAnchor.constraint(equalTo: host.bottomAnchor),
            ])
        }
        newView.isHidden = false
    }

    // MARK: - Menu / toolbar actions (routed via first responder / nil target)

    @objc private func toggleImport() {
        if importPopover.isShown { importPopover.close() }
        else { showImport() }
    }

    private func showImport() {
        guard !importPopover.isShown else { return }
        if !showingApps { sidebarVC.select(.config(.apps)) }
        importVC.prepareForPresentation()
        importPopover.contentViewController = importVC
        view.layoutSubtreeIfNeeded()
        let anchor = sidebarVC.importAnchor
        importPopover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
    }

    @objc func importZip() {
        showImport()
        importVC.pickZip()
    }
}

// MARK: - Library

extension MainViewController: NSSearchFieldDelegate {
    override func viewDidLayout() {
        super.viewDidLayout()
        layoutContent()
    }

    private func libraryChanged() {
        sidebarVC.appCount = store.config.topLevelApps.count
        if gallery != nil { list.refresh() }
        configVC.reloadFromStore()
    }

    @objc private func appsTabChanged() {
        if showingApps { show(.config(.apps)) }
    }

    private func showLibrary() {
        if gallery == nil {
            let content = LibraryGallery(list: list)
            gallery = content
            previousIDs = store.config.apps
            content.onArtwork = { [weak self] visible in
                guard let self, self.showingApps, !self.showingStore, self.usingGallery else { return }
                self.sidebarVC.showingArtwork = visible
            }
            list.onFixes = { [weak self] id in self?.showFixes(id: id) }
            list.onDLC = { [weak self] id in
                self?.setLayout(gallery: false)
                self?.list.selectGame(id)
            }
            list.onEdit = { [weak self] id, kind in self?.showEditor(id, kind: kind) }
            list.onChange = { [weak self] in
                guard let self else { return }
                if self.previousIDs != self.store.config.apps {
                    self.previousIDs = self.store.config.apps
                    self.gallery?.reload()
                    self.updateCount()
                }
            }
            list.onMetadata = { [weak self] id in
                guard let self else { return }
                self.gallery?.metadataChanged(id)
            }
        }
        view.window?.title = "Apps"
        view.window?.subtitle = ""
        view.window?.titleVisibility = .hidden
        updateCount()
        installToolbar()
        setLayout(gallery: true)
    }

    private func updateCount() {
        sidebarVC.appCount = list.games.count
    }

    private func setLayout(gallery enabled: Bool) {
        guard let gallery else { return }
        let changed = usingGallery != enabled
        let id = selectedID
        usingGallery = enabled
        sidebarVC.showingArtwork = enabled && gallery.hasArtwork

        if enabled {
            swapDetail(to: gallery)
            if changed, let id { gallery.select(store.config.appParents[id] ?? id) }
        } else {
            configVC.select(section: .apps)
            swapDetail(to: configVC.view)
            if changed, let id { list.selectGame(id) }
        }
    }

    func showEditor(_ id: Int, kind: GameEditor.Kind) {
        guard let window = view.window, window.attachedSheet == nil else { return }
        let sheet = GameEditor(kind: kind, id: id, name: list.displayName(for: id), cover: list.image(for: id))
        sheet.sizeForPresentation(in: window)
        sheet.onClose = { [weak sheet] in sheet?.dismiss(nil) }
        switch kind {
        case .achievements: AchievementPickerPresenter.present(in: sheet, store: store)
        case .onlineFix: list.populateOptions(sheet, id: id)
        }
        presentAsSheet(sheet)
    }

    private func showFixes(id: Int) {
        guard let window = view.window, window.attachedSheet == nil else { return }
        let fixesVC = FixesViewController(appID: id, name: list.displayName(for: id),
                                          store: store, parent: window) { [weak self] in
            self?.libraryChanged()
        }
        presentAsSheet(fixesVC)
    }

    // The sidebar may still have focus when the user first opens Apps. A text
    // field's editor handles its own Select All earlier in the responder chain.
    private var canSelectGames: Bool {
        showingApps && !showingStore && usingGallery && !importPopover.isShown && !list.filteredGames.isEmpty
    }

    override func selectAll(_ sender: Any?) {
        guard canSelectGames else { super.selectAll(sender); return }
        gallery?.selectAll(sender)
    }

    @objc func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(selectAll(_:)) { return canSelectGames }
        return true
    }

    @objc func findApps() {
        if !showingApps { sidebarVC.select(.config(.apps)) }
        let item = showingStore ? storeVC.search : search
        view.window?.makeFirstResponder(item.searchField)
    }

    func controlTextDidChange(_ obj: Notification) {
        let query = search.searchField.stringValue
        list.filter(query)
        gallery?.reload(search: query)
    }
}

extension MainViewController {
    private func installToolbar() {
        let item = showingStore ? storeVC.search : search
        sidebarVC.configure(search: showingApps ? item.searchField : nil, store: showingStore,
                            provider: LuaProvider.current == .hubcap ? 0 : 1)
    }
}


extension NSView {
    func animatePageChange() {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        wantsLayer = true
        let fade = CATransition()
        fade.type = .fade
        fade.duration = 0.18
        fade.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.0, 0.2, 1.0)
        layer?.add(fade, forKey: "macsteamPage")
    }
}
