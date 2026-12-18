// Store: Steam search plus LuaTools Discord-authenticated Lua/manifest installs.
// Replaces the old Hubcap catalog tab; the Hubcap store-button key lives in Settings.
import AppKit
import Foundation

@MainActor
final class GamesViewController: NSViewController {
    private let store: ConfigStore
    private let onConfigChanged: () -> Void
    private let client = LuaToolsGamesClient.shared

    private var statusIcon: NSImageView!
    private var statusLabel: NSTextField!
    private var spinner: NSProgressIndicator!
    private var usageLabel: NSTextField!
    let search = NSSearchToolbarItem(itemIdentifier: .init("store.Games.search"))
    private var searchField: NSSearchField { search.searchField }
    private(set) var posters: StorePosterGrid!
    private var emptyState: CatalogEmptyState!

    // The search provider has no browse endpoint. Keep the first shelf editorial
    // and use the same poster loader and availability checks as search results.
    static let featured = [
        (1145360, "Hades"), (367520, "Hollow Knight"), (504230, "Celeste"),
        (413150, "Stardew Valley"), (683320, "GRIS"), (383870, "Firewatch"),
        (632470, "Disco Elysium"), (2379780, "Balatro"), (1868140, "DAVE THE DIVER"),
        (588650, "Dead Cells"), (972660, "Spiritfarer"), (275850, "No Man’s Sky"),
        (553420, "TUNIC"), (1332010, "Stray"), (264710, "Subnautica")
    ].map { LuaToolsSteamGame(id: $0.0, name: $0.1, image: nil) }
    private var games: [LuaToolsSteamGame] = GamesViewController.featured
    private var isLoading = false
    private var isInstalling = false
    private var installingAppID: Int?
    private var usageRemaining: Int?
    private lazy var hubcapInstaller = HubcapStoreInstaller(store: store)
    private var searchTask: Task<Void, Never>?
    private var usageTask: Task<Void, Never>?
    private var searchGeneration = 0

    init(store: ConfigStore, onConfigChanged: @escaping () -> Void) {
        self.store = store
        self.onConfigChanged = onConfigChanged
        super.init(nibName: nil, bundle: nil)
        // The controller lives as long as the main window, so the token isn't kept.
        _ = NotificationCenter.default.addObserver(
            forName: LuaProvider.didChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isViewLoaded else { return }
                self.refreshUsage()
            }
        }
    }


    required init?(coder: NSCoder) { fatalError() }

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 690, height: 520))


        statusIcon = NSImageView()
        statusIcon.symbolConfiguration = .init(pointSize: 14, weight: .regular)
        statusIcon.setAccessibilityElement(false)
        statusIcon.image = NSImage(systemSymbolName: StatusTone.neutral.symbol,
                                   accessibilityDescription: nil)
        statusIcon.contentTintColor = StatusTone.neutral.color

        statusLabel = NSTextField(labelWithString: "Search Steam to add a game")
        statusLabel.font = .systemFont(ofSize: 12)
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        statusLabel.textColor = Colors.secondaryText
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.maximumNumberOfLines = 1

        usageLabel = NSTextField(labelWithString: "")
        usageLabel.font = Typography.caption
        usageLabel.textColor = Colors.secondaryText
        usageLabel.alignment = .right
        usageLabel.lineBreakMode = .byTruncatingTail
        usageLabel.maximumNumberOfLines = 1
        usageLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        usageLabel.setContentHuggingPriority(.required, for: .horizontal)
        usageLabel.setAccessibilityLabel("LuaTools daily download limit")

        spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        spinner.translatesAutoresizingMaskIntoConstraints = false

        let statusRow = NSStackView(views: [statusIcon, statusLabel, spinner,
                                            NSView(), usageLabel])
        statusRow.orientation = .horizontal
        statusRow.alignment = .centerY
        statusRow.spacing = 8
        statusRow.translatesAutoresizingMaskIntoConstraints = false
        statusIcon.widthAnchor.constraint(equalToConstant: 18).isActive = true

        search.preferredWidthForSearchField = 210
        searchField.placeholderString = "Search Steam by game name or App ID"
        searchField.delegate = self
        searchField.sendsSearchStringImmediately = true
        searchField.sendsWholeSearchString = false
        searchField.setAccessibilityLabel("Search Steam games")

        posters = StorePosterGrid(count: { [weak self] in self?.games.count ?? 0 }) { [weak self] index in
            guard let self, self.games.indices.contains(index) else { return nil }
            let game = self.games[index]
            let configured = self.store.config.apps.contains(game.id)
            let busy = self.installingAppID == game.id
            return .init(id: game.id, name: game.name, detail: "App ID \(game.id)",
                         actionTitle: configured ? "Added" : (busy ? "Adding…" : "Add"),
                         enabled: !configured && !self.isInstalling && (self.usageRemaining ?? 1) > 0,
                         complete: configured, adding: busy, action: { [weak self] in self?.add(game) })
        }

        emptyState = CatalogEmptyState(symbol: "gamecontroller", prompt: "Search Steam",
                                       hint: "Enter a game name or App ID to see results.")
        posters.mount(in: root, empty: emptyState, footer: statusRow)
        emptyState.isHidden = true
        view = root
        updateStatus()
    }

    override func viewDidAppear() {
        super.viewDidAppear()
        store.load()
        if searchField.stringValue.isEmpty { showFeatured() }
        refreshUsage()
    }

    func reloadFromStore() {
        guard isViewLoaded else { return }
        store.load()
        posters.refreshActions()
    }

    // MARK: - Search

    private func showFeatured() {
        games = Self.featured
        posters.isHidden = false
        emptyState.isHidden = true
        posters.reloadData()
        posters.contentView.scroll(to: .zero)
        setBusy(false)
    }

    private func scheduleSearch(_ query: String) {
        posters.beginSearch(query)
        searchTask?.cancel()
        searchGeneration += 1
        let generation = searchGeneration
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            showFeatured()
            return
        }
        setBusy(true)
        showEmpty("Searching Steam…")
        searchTask = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(nanoseconds: 380_000_000)
            guard !Task.isCancelled else { return }
            do {
                let results = try await client.search(trimmed)
                guard !Task.isCancelled, generation == self.searchGeneration else { return }
                self.games = results
                self.posters.contentView.scroll(to: .zero)
                self.setBusy(false)
                self.posters.reloadData()
                if results.isEmpty {
                    self.showEmpty("No Steam games matched that search.")
                } else {
                    self.posters.isHidden = false
                    self.emptyState.isHidden = true
                }
                self.updateStatus()
            } catch {
                guard !Task.isCancelled, generation == self.searchGeneration else { return }
                self.setBusy(false)
                self.games = []
                self.posters.reloadData()
                self.showEmpty(error.localizedDescription)
                self.updateStatus(error: error.localizedDescription)
            }
        }
    }

    // MARK: - Add flow

    private func add(_ game: LuaToolsSteamGame) {
        guard !isInstalling else { return }
        if store.config.apps.contains(game.id) { return }
        isInstalling = true
        installingAppID = game.id
        posters.refreshActions()
        let provider = LuaProvider.current
        setStatus("Checking \(provider.title) sources for \(game.name)…", tone: .neutral)

        Task { [weak self] in
            guard let self else { return }
            defer {
                self.isInstalling = false
                self.installingAppID = nil
                self.posters.refreshActions()
                self.refreshUsage()
            }
            if provider == .hubcap {
                await self.addViaHubcap(game)
                return
            }
            do {
                let sources = try await client.sources(appID: game.id)
                guard let source = sources.first else { throw LuaToolsGamesError.noSources }

                if !(await LuaToolsAuth.shared.isSignedIn()) {
                    self.setStatus("Complete Discord sign-in in your browser…", tone: .neutral)
                    _ = try await LuaToolsAuth.shared.signIn()
                    NSApp.activate(ignoringOtherApps: true)
                }

                self.setStatus("Downloading Lua + manifests for \(game.name)…", tone: .neutral)
                let data = try await client.downloadManifest(
                    appID: game.id, source: source, gameName: game.name)
                self.setStatus("Installing Lua + manifests for \(game.name)…", tone: .neutral)
                _ = try LuaToolsManifestInstaller.installManifest(
                    data: data, appID: game.id, store: self.store)
                self.onConfigChanged()
                try? await SteamLibraryActivation.refresh(appID: game.id)
                self.updateStatusAfterAdd()
            } catch {
                self.setStatus(error.localizedDescription, tone: .bad)
            }
        }
    }

    private func addViaHubcap(_ game: LuaToolsSteamGame) async {
        do {
            setStatus("Downloading Lua + manifests for \(game.name) from Hubcap…", tone: .neutral)
            try await hubcapInstaller.install(appID: game.id)
            onConfigChanged()
            updateStatusAfterAdd()
        } catch {
            setStatus(error.localizedDescription, tone: .bad)
        }
    }

    private func updateStatusAfterAdd() {
        setStatus(searchField.stringValue.isEmpty ? "Featured games" : "\(games.count) results", tone: .neutral)
    }

    // MARK: - UI state

    private func setBusy(_ busy: Bool) {
        isLoading = busy
        if busy { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        updateStatus()
    }

    private func updateStatus(error: String? = nil) {
        if let error {
            setStatus(error, tone: .bad)
            return
        }
        if isLoading || isInstalling { return }
        if searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            setStatus("Featured games", tone: .neutral)
        } else if games.isEmpty {
            setStatus("Search Steam to add a game", tone: .neutral)
        } else {
            setStatus("\(games.count) game\(games.count == 1 ? "" : "s") found", tone: .ok)
        }
    }

    private func setStatus(_ text: String, tone: StatusTone) {
        statusIcon.image = NSImage(systemSymbolName: tone.symbol,
                                   accessibilityDescription: nil)
        statusIcon.contentTintColor = tone.color
        statusLabel.stringValue = text
        statusLabel.toolTip = text
    }

    private func refreshUsage() {
        usageTask?.cancel()
        if LuaProvider.current == .hubcap {
            usageRemaining = nil
            usageLabel.stringValue = "Source: Hubcap"
            usageLabel.textColor = Colors.secondaryText
            posters.refreshActions()
            return
        }
        usageTask = Task { [weak self] in
            guard let self else { return }
            guard await LuaToolsAuth.shared.isSignedIn() else {
                self.usageRemaining = nil
                self.usageLabel.stringValue = "LuaTools: sign in to see limit"
                self.usageLabel.textColor = Colors.secondaryText
                self.posters.refreshActions()
                return
            }
            self.usageLabel.stringValue = "LuaTools: checking limit…"
            self.usageLabel.textColor = Colors.secondaryText
            guard let usage = await self.client.usage() else {
                if !Task.isCancelled {
                    self.usageRemaining = nil
                    self.usageLabel.stringValue = "LuaTools: limit unavailable"
                    self.posters.refreshActions()
                }
                return
            }
            guard !Task.isCancelled else { return }
            self.usageRemaining = usage.remaining
            if usage.remaining > 0 {
                self.usageLabel.stringValue =
                    "LuaTools: \(usage.remaining) game\(usage.remaining == 1 ? "" : "s") left today"
                self.usageLabel.textColor = Colors.secondaryText
            } else {
                self.usageLabel.stringValue = "LuaTools: daily limit reached"
                self.usageLabel.textColor = .systemOrange
            }
            self.posters.refreshActions()
        }
    }

    private func showEmpty(_ text: String) {
        if searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            emptyState.configure(symbol: "gamecontroller", prompt: "Search Steam",
                                 hint: "Enter a game name or App ID to see results.")
        } else if isLoading {
            emptyState.configure(symbol: "magnifyingglass", prompt: "Searching Steam…", hint: "")
        } else {
            emptyState.configure(symbol: "magnifyingglass", prompt: "No results", hint: text)
        }
        games.removeAll()
        posters.reloadData()
        emptyState.isHidden = false
    }
}

// MARK: - Search field

extension GamesViewController: NSSearchFieldDelegate {
    func controlTextDidChange(_ obj: Notification) {
        scheduleSearch(searchField.stringValue)
    }
}
