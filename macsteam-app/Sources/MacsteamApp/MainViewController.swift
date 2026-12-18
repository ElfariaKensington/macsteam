// Main split view controller
import AppKit

final class MainViewController: NSSplitViewController {
    let store: ConfigStore

    private var sidebarVC: SidebarViewController!
    private var detailContainerVC: NSViewController!
    private let importPopover = NSPopover()
    private let importItem = NSToolbarItem(itemIdentifier: .importApps)
    private var importVC: ImportViewController!
    private var configVC: ConfigViewController!
    private let steamVC = SteamViewController()
    private var storeVC: StoreViewController!

    private var gallery: LibraryGallery?
    private var list: AppCardListView { configVC.appsCardList }
    private var usingGallery = true
    private var showingApps: Bool { activeItem == .config(.apps) }
    private let appsTabs = NSSegmentedControl(labels: ["Installed", "Store"], trackingMode: .selectOne, target: nil, action: nil)
    private var showingStore: Bool { showingApps && appsTabs.selectedSegment == 1 }
    private var selectedID: Int? { usingGallery ? gallery?.currentID : list.selectedID }
    private var previousIDs: [Int] = []
    private let search = NSSearchToolbarItem(itemIdentifier: .librarySearch)
    enum Item: Equatable {
        case steam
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
        importPopover.behavior = .applicationDefined
        importPopover.delegate = self
        importVC.onClose = { [weak self] in self?.importPopover.close() }
        importItem.label = "Import Apps"
        importItem.toolTip = "Import Apps (⌘I)"
        importItem.image = NSImage(systemSymbolName: "plus", accessibilityDescription: "Import Apps")
        importItem.target = self
        importItem.action = #selector(toggleImport)
        importItem.visibilityPriority = .high
        if #unavailable(macOS 14) {
            let button = NSButton(image: importItem.image!, target: self, action: #selector(toggleImport))
            button.bezelStyle = .texturedRounded
            importItem.view = button
        }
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
        detailContainerVC.addChild(steamVC)
        detailContainerVC.addChild(storeVC)
        detailContainerVC.addChild(configVC)

        sidebarVC = SidebarViewController(onSelect: { [weak self] item in
            self?.show(item)
        })

        let sidebarItem = NSSplitViewItem(sidebarWithViewController: sidebarVC)
        sidebarItem.minimumThickness = 204
        sidebarItem.preferredThicknessFraction = 0.196
        sidebarItem.maximumThickness = 240
        sidebarItem.canCollapse = true

        let detailItem = NSSplitViewItem(viewController: detailContainerVC)
        detailItem.minimumThickness = 414

        if #available(macOS 26, *) { detailItem.automaticallyAdjustsSafeAreaInsets = true }
        sidebarItem.collapseBehavior = .useConstraints
        sidebarVC.appCount = store.config.topLevelApps.count
        appsTabs.selectedSegment = 0
        appsTabs.segmentStyle = .rounded
        appsTabs.segmentDistribution = .fillEqually
        appsTabs.controlSize = .large
        appsTabs.target = self
        appsTabs.action = #selector(appsTabChanged)
        appsTabs.setAccessibilityLabel("Apps")
        appsTabs.frame.size = NSSize(width: 176, height: 32)
        search.searchField.placeholderString = "Search Apps"
        search.searchField.delegate = self
        search.preferredWidthForSearchField = 210
        search.searchField.setAccessibilityLabel("Search Apps")

        addSplitViewItem(sidebarItem)
        addSplitViewItem(detailItem)

        super.loadView()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        if activeItem == nil {
            sidebarVC.select(.config(.apps))
        }
    }

    // MARK: - Detail routing

    private func show(_ item: Item) {
        activeItem = item
        if !showingApps { sidebarVC.showingArtwork = false }
        let child: NSViewController
        let title: String
        switch item {
        case .steam:
            child = steamVC
            title = "Steam"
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
        view.window?.titleVisibility = showingApps ? .hidden : .visible
        view.window?.titlebarAppearsTransparent = false
        if #available(macOS 26, *), showingStore {
            view.window?.titlebarAppearsTransparent = true
            sidebarVC.showingArtwork = true
        }
        swapDetail(to: child.view)
        installToolbar()
    }

    private func swapDetail(to newView: NSView) {
        let host = detailContainerVC.view
        guard newView.superview !== host else { return }
        host.subviews.forEach { $0.removeFromSuperview() }
        newView.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(newView)
        let safe = host.safeAreaLayoutGuide
        var extended = false
        if #available(macOS 26, *) { extended = newView === gallery || showingStore }
        NSLayoutConstraint.activate([
            newView.topAnchor.constraint(equalTo: extended ? host.topAnchor : safe.topAnchor),
            newView.leadingAnchor.constraint(equalTo: extended ? host.leadingAnchor : safe.leadingAnchor),
            newView.trailingAnchor.constraint(equalTo: safe.trailingAnchor),
            newView.bottomAnchor.constraint(equalTo: host.bottomAnchor),
        ])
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
        if #available(macOS 14, *) {
            importPopover.show(relativeTo: importItem)
        } else if let anchor = importItem.view {
            importPopover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
        }
    }

    @objc func importZip() {
        showImport()
        importVC.pickZip()
    }
}

extension MainViewController: NSPopoverDelegate {
    func popoverDidClose(_ notification: Notification) {
        if !showingApps { installToolbar() }
    }
}

// MARK: - Library

extension MainViewController: NSSearchFieldDelegate {
    override func viewDidLayout() {
        super.viewDidLayout()
        guard showingApps, !showingStore, let gallery else { return }
        if #available(macOS 26, *) {
            let safe = detailContainerVC.view.safeAreaInsets
            gallery.leadingInset = safe.left
            gallery.topInset = safe.top
        }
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
        if #available(macOS 26, *) { view.window?.titlebarAppearsTransparent = enabled }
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

    @objc func findApps() {
        if !showingApps { sidebarVC.select(.config(.apps)) }
        let item = showingStore ? storeVC.search : search
        item.beginSearchInteraction()
    }

    func controlTextDidChange(_ obj: Notification) {
        let query = search.searchField.stringValue
        list.filter(query)
        gallery?.reload(search: query)
    }
}

// MARK: - Toolbar

extension MainViewController: NSToolbarDelegate {
    private func installToolbar() {
        guard let toolbar = view.window?.toolbar else { return }
        toolbar.centeredItemIdentifiers = [.appsTabs, .storeSource]
        let ids = toolbarDefaultItemIdentifiers(toolbar)
        let previous = toolbar.items.map(\.itemIdentifier)
        let movingTabs = previous.contains(.appsTabs) && ids.contains(.appsTabs)
            && previous.contains(.storeSource) != showingStore
        let startX = appsTabs.convert(appsTabs.bounds, to: nil).midX
        let common = zip(ids, previous).prefix { $0 == $1 }.count
        for i in (common..<previous.count).reversed() { toolbar.removeItem(at: i) }
        for i in common..<ids.count { toolbar.insertItem(withItemIdentifier: ids[i], at: i) }
        let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if movingTabs, !reduced {
            view.window?.contentView?.superview?.layoutSubtreeIfNeeded()
            let offset = startX - appsTabs.convert(appsTabs.bounds, to: nil).midX
            appsTabs.wantsLayer = true
            let settle = CABasicAnimation(keyPath: "transform.translation.x")
            settle.fromValue = offset
            settle.toValue = 0
            settle.duration = 0.36
            settle.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.85, 0.25, 1)
            appsTabs.layer?.add(settle, forKey: "tabsSettle")
        }
        if showingStore && !previous.contains(.storeSource) {
            Self.revealSourcePicker(storeVC.picker, reduceMotion: reduced)
        }
    }

    static func revealSourcePicker(_ picker: NSSegmentedControl, reduceMotion: Bool) {
        picker.wantsLayer = true
        guard let layer = picker.layer else { return }
        layer.removeAnimation(forKey: "storeSourceReveal")
        guard !reduceMotion else { return }
        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0, 0, 1, 1]
        fade.keyTimes = [0, 0.12, 0.82, 1]
        let expand = CABasicAnimation(keyPath: "transform.scale")
        expand.fromValue = 0.88
        expand.toValue = 1
        let slide = CABasicAnimation(keyPath: "transform.translation.x")
        slide.fromValue = -14
        slide.toValue = 0
        for motion in [expand, slide] {
            motion.duration = 0.38
            motion.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.85, 0.25, 1)
        }
        fade.duration = 0.38
        let group = CAAnimationGroup()
        group.animations = [fade, expand, slide]
        group.duration = 0.38
        layer.add(group, forKey: "storeSourceReveal")
    }

    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        var ids: [NSToolbarItem.Identifier] = [.flexibleSpace, .toggleSidebar, .sidebarTrackingSeparator]
        if showingApps || importPopover.isShown { ids.append(.importApps) }
        if showingApps { ids += [.flexibleSpace, .appsTabs] }
        if showingStore { ids.append(.storeSource) }
        ids.append(.flexibleSpace)
        if showingApps { ids.append(showingStore ? storeVC.search.itemIdentifier : .librarySearch) }
        return ids
    }

    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] {
        [.flexibleSpace, .toggleSidebar, .sidebarTrackingSeparator, .importApps, .appsTabs, .librarySearch, .storeSource, storeVC.search.itemIdentifier]
    }

    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier,
                 willBeInsertedIntoToolbar flag: Bool) -> NSToolbarItem? {
        switch id {
        case .importApps: return importItem
        case .appsTabs:
            let tabs = NSToolbarItem(itemIdentifier: id)
            tabs.label = "Apps"
            tabs.view = appsTabs
            tabs.visibilityPriority = .high
            return tabs
        case .librarySearch: return search
        case .storeSource:
            let source = NSToolbarItem(itemIdentifier: id)
            source.label = "Install source within Steam"
            source.view = storeVC.picker
            return source
        case storeVC.search.itemIdentifier: return storeVC.search
        default: return nil
        }
    }
}

private extension NSToolbarItem.Identifier {
    static let importApps = Self("apps.import")
    static let appsTabs = Self("apps.tabs")
    static let storeSource = Self("store.source")
    static let librarySearch = Self("library.search")
}
