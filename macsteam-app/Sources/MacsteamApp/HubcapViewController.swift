import AppKit

@MainActor
final class HubcapViewController: NSViewController {
    let store: ConfigStore
    let onConfigChanged: () -> Void

    // Keep all Hubcap API behavior in HubcapClient. This view only orchestrates UI state.
    private let client = HubcapClient()
    private lazy var storeInstaller = HubcapStoreInstaller(client: client, store: store)
    let search = NSSearchToolbarItem(itemIdentifier: .init("store.Hubcap.search"))
    private var searchField: NSSearchField { search.searchField }
    private weak var catalogFooter: NSStackView?
    private var refreshButton: NSButton!
    private var loadMoreButton: NSButton!
    private(set) var posters: StorePosterGrid!
    private var statusLabel: NSTextField!
    private var copyStatusButton: NSButton!
    private var spinner: NSProgressIndicator!
    private var emptyState: CatalogEmptyState!
    private var library = StoreCatalog<HubcapGame>()
    private var searchResults: [HubcapGame]?
    private var games: [HubcapGame] { searchResults ?? library.items }
    private var totalCount = 0
    private var pageTask: Task<Void, Never>?
    private var pageFailed = false
    private var canLoadMore: Bool {
        searchResults == nil && !isBusy && pageTask == nil && library.hasMore && library.offset < totalCount
    }
    private var installingAppID: Int?
    private var isBusy = false
    private var isSearching = false
    private var searchGeneration = 0
    private var activeQuery = ""
    private var searchTask: Task<Void, Never>?

    init(store: ConfigStore, onConfigChanged: @escaping () -> Void) {
        self.store = store
        self.onConfigChanged = onConfigChanged
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 820, height: 680))
        root.translatesAutoresizingMaskIntoConstraints = false

        search.preferredWidthForSearchField = 210
        searchField.placeholderString = "Search Hubcap by title or App ID"
        searchField.setAccessibilityLabel("Search Hubcap games by title or App ID")
        searchField.delegate = self
        searchField.target = self
        searchField.action = #selector(searchFieldSubmitted)

        refreshButton = GlassButton(
            image: NSImage(systemSymbolName: "arrow.clockwise", accessibilityDescription: "Refresh")!,
            target: self,
            action: #selector(refreshLibrary)
        )
        (refreshButton as? GlassButton)?.symbolName = "arrow.clockwise"
        refreshButton.controlSize = .large
        refreshButton.toolTip = "Reload the first 100 games"
        refreshButton.setAccessibilityLabel("Reload first 100 Hubcap games")
        refreshButton.translatesAutoresizingMaskIntoConstraints = false
        styleIconButton(refreshButton)

        // MARK: Results

        posters = StorePosterGrid(count: { [weak self] in self?.games.count ?? 0 }) { [weak self] index in
            guard let self, self.games.indices.contains(index) else { return nil }
            return self.poster(for: self.games[index])
        }

        emptyState = CatalogEmptyState(
            symbol: "books.vertical",
            prompt: "Browse the Hubcap library",
            hint: "Load a page to start browsing."
        )
        emptyState.isHidden = true

        // MARK: Footer actions

        spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.translatesAutoresizingMaskIntoConstraints = false

        statusLabel = NSTextField(wrappingLabelWithString: "Enter your Hubcap API key to load the library.")
        statusLabel.font = Typography.caption
        statusLabel.textColor = Colors.secondaryText
        statusLabel.isSelectable = true
        statusLabel.maximumNumberOfLines = 2
        statusLabel.allowsEditingTextAttributes = false
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        copyStatusButton = GlassButton(
            image: NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: "Copy status")!,
            target: self,
            action: #selector(copyStatus)
        )
        (copyStatusButton as? GlassButton)?.symbolName = "doc.on.doc"
        copyStatusButton.controlSize = .small
        copyStatusButton.toolTip = "Copy status"
        copyStatusButton.setAccessibilityLabel("Copy status")
        copyStatusButton.translatesAutoresizingMaskIntoConstraints = false
        styleIconButton(copyStatusButton)

        loadMoreButton = makeButton(
            title: "Load 100 More",
            target: self,
            action: #selector(loadMoreLibrary)
        )
        loadMoreButton.controlSize = .regular
        stylePrimaryButton(loadMoreButton)

        let footerStatus = NSStackView(views: [spinner, statusLabel, copyStatusButton])
        footerStatus.orientation = .horizontal
        footerStatus.alignment = .centerY
        footerStatus.spacing = 8
        footerStatus.translatesAutoresizingMaskIntoConstraints = false
        footerStatus.setContentHuggingPriority(.defaultLow, for: .horizontal)

        let footer = NSStackView(views: [footerStatus, refreshButton, loadMoreButton])
        footer.orientation = .horizontal
        footer.alignment = .centerY
        footer.spacing = 12
        footer.translatesAutoresizingMaskIntoConstraints = false
        footerStatus.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        posters.onNearEnd = { [weak self] in
            guard let self, !self.pageFailed, self.canLoadMore else { return }
            self.loadMoreLibrary()
        }
        loadMoreButton.isEnabled = false
        catalogFooter = footer
        posters.mount(in: root, empty: emptyState, footer: footer)
        updateEmptyState()
        view = root
    }

    func poster(for game: HubcapGame) -> StorePosterGrid.Game {
        let installed = isInstalled(game)
        let available = game.appID != nil && game.manifestAvailable
        let detail = "App ID \(game.id)  ·  \(game.appType?.capitalized ?? "App")"
        return .init(id: game.appID, name: game.name, detail: detail,
                     actionTitle: installed ? "Remove" : (available ? "Install" : "No manifest"),
                     enabled: !isBusy && (installed || available), complete: installed,
                     adding: installingAppID != nil && installingAppID == game.appID,
                     action: { [weak self] in
            guard let self, !self.isBusy, let id = game.appID else { return }
            guard installed else { self.install(game: game); return }
            do {
                try self.store.removeApps([id])
                self.onConfigChanged()
            } catch {
                self.setStatus(error.localizedDescription, tone: .bad)
            }
        })
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        posters.needsLayout = true
        refreshInstalledState()
        if !isBusy && library.items.isEmpty && searchField.stringValue.isEmpty {
            loadLibrary(reset: true)
        }
    }

    deinit {
        searchTask?.cancel()
        pageTask?.cancel()
    }

    func credentialsChanged() {
        guard isViewLoaded else { return }
        searchTask?.cancel()
        searchGeneration += 1
        isSearching = false
        searchField.stringValue = ""
        activeQuery = ""
        pageTask?.cancel()
        pageTask = nil
        library = StoreCatalog()
        searchResults = nil
        totalCount = 0
        posters.beginSearch("")
        posters.reloadData()
        updateEmptyState()
        setBusy(false)
        if view.window != nil { loadLibrary(reset: true) }
    }

    static func validateHubcapKey(_ raw: String) throws -> String {
        let key = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard key.range(
            of: #"^smm_[0-9a-f]{96}$"#,
            options: .regularExpression
        ) != nil else {
            throw HubcapClientError.invalidAPIKey
        }
        return key
    }

    // MARK: Search

    @objc private func searchFieldSubmitted() {
        scheduleSearch(immediate: true)
    }

    @objc private func refreshLibrary() {
        guard !isBusy else { return }
        if searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            searchTask?.cancel()
            searchGeneration += 1
            isSearching = false
            updateActivityIndicator()
            loadLibrary(reset: true)
        } else {
            scheduleSearch(immediate: true)
        }
    }

    @objc private func loadMoreLibrary() {
        guard !isBusy else { return }
        guard searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }
        loadLibrary(reset: false)
    }

    func controlTextDidChange(_ obj: Notification) {
        scheduleSearch()
    }

    private func scheduleSearch(immediate: Bool = false) {
        let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        // Ending editing by pressing a poster must not reload the item under the pointer.
        guard immediate || query != activeQuery else { return }
        activeQuery = query
        searchTask?.cancel()
        searchGeneration += 1
        let generation = searchGeneration
        isSearching = false
        updateActivityIndicator()

        if !query.isEmpty {
            pageTask?.cancel()
            pageTask = nil
            updateActivityIndicator()
        }
        searchResults = query.isEmpty ? nil : []
        posters.beginSearch(query)

        if query.isEmpty {
            posters.reloadData()
            emptyState.configure(
                symbol: "books.vertical",
                prompt: "Browse the Hubcap library",
                hint: "Search the full Hubcap catalog by title or App ID."
            )
            updateEmptyState()
            updateCatalogStatus()
            return
        }

        loadMoreButton.isEnabled = false

        guard query.count >= 3 else {
            posters.reloadData()
            emptyState.configure(
                symbol: "text.magnifyingglass",
                prompt: "Search needs 3 characters",
                hint: "Enter at least 3 characters to search Hubcap by title or App ID."
            )
            emptyState.isHidden = false
            setStatus("Enter at least 3 characters to search Hubcap.", tone: .neutral)
            return
        }

        guard let key = currentKey() else {
            posters.reloadData()
            emptyState.configure(
                symbol: "key",
                prompt: "Connect to Hubcap to search",
                hint: "Add a valid API key in Settings → Sources → Hubcap."
            )
            updateEmptyState()
            loadMoreButton.isEnabled = false
            return
        }

        emptyState.configure(
            symbol: "magnifyingglass",
            prompt: "Searching Hubcap…",
            hint: "Looking across the Hubcap catalog."
        )
        posters.reloadData()
        emptyState.isHidden = false
        setStatus("Searching Hubcap for “\(query)”…", tone: .neutral)

        searchTask = Task { [weak self] in
            do {
                if !immediate {
                    try await Task.sleep(for: .milliseconds(250))
                }
                guard let self, !Task.isCancelled else { return }
                await self.performHubcapSearch(query: query, apiKey: key, generation: generation)
            } catch {
                // Cancellation during the debounce interval is expected.
            }
        }
    }

    private func performHubcapSearch(query: String, apiKey: String, generation: Int) async {
        guard generation == searchGeneration, !Task.isCancelled else { return }
        isSearching = true
        updateActivityIndicator()

        do {
            let results = try await client.searchGames(
                query: query,
                apiKey: apiKey,
                appID: query.allSatisfy { $0.isNumber }
            )

            guard
                !Task.isCancelled,
                generation == searchGeneration,
                query == searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
                HubcapCredentialStore.apiKey == apiKey
            else { return }

            isSearching = false
            updateActivityIndicator()
            searchResults = deduplicateAndSort(results)
            posters.reloadData()

            emptyState.configure(
                symbol: "magnifyingglass",
                prompt: "No games found",
                hint: "Try another title or App ID."
            )
            updateEmptyState()
            setStatus(
                games.isEmpty
                    ? "No Hubcap games matched “\(query)”."
                    : "Found \(games.count) Hubcap result(s) for “\(query)”.",
                tone: games.isEmpty ? .neutral : .ok
            )
        } catch {
            guard
                !Task.isCancelled,
                generation == searchGeneration,
                query == searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines),
                HubcapCredentialStore.apiKey == apiKey
            else { return }

            isSearching = false
            updateActivityIndicator()
            posters.reloadData()
            emptyState.configure(
                symbol: "exclamationmark.triangle",
                prompt: "Hubcap search failed",
                hint: error.localizedDescription
            )
            updateEmptyState()
            setStatus(error.localizedDescription, tone: .bad)
        }
    }

    private func loadLibrary(reset: Bool) {
        guard !isBusy, reset || canLoadMore, let key = currentKey() else { return }
        if reset {
            pageTask?.cancel()
            setBusy(true, status: "Loading first 100 games…")
        }
        let offset = reset ? 0 : library.offset
        pageFailed = false
        loadMoreButton.isEnabled = false
        pageTask = Task { [weak self, client] in
            guard let self else { return }
            defer {
                if !Task.isCancelled {
                    self.pageTask = nil
                    if reset { self.setBusy(false) }
                    self.loadMoreButton.isEnabled = self.canLoadMore
                    self.updateActivityIndicator()
                }
            }
            do {
                let page = try await client.libraryPage(apiKey: key, limit: 100, offset: offset)
                guard !Task.isCancelled, HubcapCredentialStore.apiKey == key else { return }
                if reset { library = StoreCatalog() }
                totalCount = page.totalCount
                let inserted = library.append(page.games, consumed: page.games.count,
                                              more: offset + page.games.count < totalCount)
                if reset {
                    searchResults = nil
                    posters.beginSearch("")
                    posters.reloadData()
                    emptyState.configure(symbol: "books.vertical", prompt: "Browse the Hubcap library",
                                         hint: "Search for a game or scroll through the catalog.")
                    updateEmptyState()
                } else {
                    posters.appendItems(inserted)
                }
                if !isBusy || reset { updateCatalogStatus() }
            } catch {
                guard !Task.isCancelled else { return }
                pageFailed = true
                setStatus(error.localizedDescription, tone: .bad)
            }
        }
        updateActivityIndicator()
    }

    private func updateCatalogStatus() {
        if library.items.isEmpty {
            setStatus("Hubcap returned no games.", tone: .neutral)
        } else if library.offset < totalCount {
            setStatus(
                "Showing \(library.items.count) of \(totalCount) games.",
                tone: .ok
            )
        } else {
            setStatus("Showing all \(library.items.count) Hubcap games.", tone: .ok)
        }

        loadMoreButton.isEnabled = canLoadMore
    }

    // MARK: Install

    private func deduplicateAndSort(_ input: [HubcapGame]) -> [HubcapGame] {
        var seen = Set<String>()
        return input
            .filter { seen.insert($0.id).inserted }
            .sorted {
                let order = $0.name.localizedCaseInsensitiveCompare($1.name)
                if order == .orderedSame {
                    return $0.id.localizedStandardCompare($1.id) == .orderedAscending
                }
                return order == .orderedAscending
            }
    }

    private func install(game: HubcapGame) {
        guard !isBusy, let appID = game.appID, !store.containsApp(appID), currentKey() != nil else { return }
        installingAppID = appID
        setBusy(true)
        Task {
            defer {
                installingAppID = nil
                setBusy(false)
            }
            do {
                try await storeInstaller.install(appID: appID)
                onConfigChanged()
            } catch {
                setStatus(error.localizedDescription, tone: .bad)
            }
        }
    }

    // MARK: Helpers

    private func currentKey() -> String? {
        guard let key = HubcapCredentialStore.apiKey else {
            emptyState.configure(symbol: "key", prompt: "Connect to Hubcap",
                                 hint: "Add an API key in Settings → Sources → Hubcap.")
            setStatus("Hubcap is not connected.", tone: .neutral)
            return nil
        }

        do {
            return try Self.validateHubcapKey(key)
        } catch {
            if !isBusy {
                setStatus(error.localizedDescription, tone: .bad)
            }
            return nil
        }
    }

    private func isInstalled(_ game: HubcapGame) -> Bool {
        guard let appID = game.appID else { return false }
        return store.containsApp(appID)
    }

    func refreshInstalledState() {
        posters.refreshActions()
    }

    private func updateEmptyState() {
        let connected = HubcapCredentialStore.apiKey != nil
        posters.hasCatalog = connected
        catalogFooter?.isHidden = !connected
        emptyState.isHidden = !games.isEmpty
    }

    private enum ButtonRole {
        case primary
        case secondary
        case destructive
    }

    private func styleButton(_ button: NSButton, role: ButtonRole = .secondary) {
        button.applyCapsuleStyle()
        button.controlSize = .regular
        button.font = .systemFont(ofSize: 13, weight: role == .primary ? .semibold : .medium)
        button.alignment = .center
        button.contentTintColor = role == .destructive ? .systemRed : .labelColor
    }

    private func stylePrimaryButton(_ button: NSButton) {
        styleButton(button, role: .primary)
        button.contentTintColor = .controlAccentColor
    }

    private func styleSecondaryButton(_ button: NSButton) {
        styleButton(button, role: .secondary)
    }

    private func styleIconButton(_ button: NSButton) {
        button.applyCapsuleStyle()
        button.controlSize = .regular
        button.contentTintColor = .secondaryLabelColor
        button.imageScaling = .scaleProportionallyDown
    }

    @objc private func copyStatus() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(statusLabel.stringValue, forType: .string)
    }

    private func setBusy(_ busy: Bool, status: String? = nil) {
        if busy {
            searchTask?.cancel()
            searchGeneration += 1
            isSearching = false
        }
        isBusy = busy
        updateActivityIndicator()

        searchField.isEnabled = !busy
        refreshButton.isEnabled = !busy
        posters.refreshActions()

        loadMoreButton.isEnabled = canLoadMore

        if let status {
            setStatus(status, tone: .neutral)
        }
    }

    private func updateActivityIndicator() {
        let active = (isBusy && installingAppID == nil) || isSearching || pageTask != nil
        spinner.isHidden = !active
        if active {
            spinner.startAnimation(nil)
        } else {
            spinner.stopAnimation(nil)
        }
    }

    private func setStatus(_ text: String, tone: StatusTone) {
        statusLabel.stringValue = text
        statusLabel.textColor = tone.color
    }
}

extension HubcapViewController: NSSearchFieldDelegate {
    func controlTextDidEndEditing(_ obj: Notification) {
        scheduleSearch()
    }
}

private enum HubcapInstallError: LocalizedError {
    case appIDMismatch(requested: Int)
    case downloadEmpty

    var errorDescription: String? {
        switch self {
        case .appIDMismatch(let id):
            return "Hubcap returned Lua that does not contain App \(id)."
        case .downloadEmpty:
            return "Hubcap returned an empty Lua download."
        }
    }
}
