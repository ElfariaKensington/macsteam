import AppKit
import GlassChrome
import QuartzCore

// One transparent Metal layer. Text editing, accessibility, menus and controller
// actions stay with the host. The renderer never takes a screenshot of the desktop.
final class GlassChromeView: NSView {
    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    private let metal = CAMetalLayer()
    private final class Renderer {
        let handle: OpaquePointer?
        init(_ layer: CAMetalLayer) { handle = msCreate(Unmanaged.passUnretained(layer).toOpaque()) }
        deinit { msDestroy(handle) }
    }
    private lazy var owner = Renderer(metal)
    private var renderer: OpaquePointer? { owner.handle }
    private var metrics = MSLayout()
    private var tracking: NSTrackingArea?
    private var scheduled = false
    private var clockLink: ((Bool) -> Void)?
    private var setClockRate: ((Bool) -> Void)?
    @available(macOS 14, *)
    private final class FrameTarget: NSObject {
        weak var view: GlassChromeView?
        @MainActor @objc func tick(_ link: CADisplayLink) {
            guard let view else { link.invalidate(); return }
            view.paint()
        }
    }
    private var lastTime = CACurrentMediaTime()
    private var lastSyncPaint: CFTimeInterval = 0
    private var scrollBoostUntil: CFTimeInterval = 0
    private var resizeOrigin: (CGFloat, CGFloat)?
    private var pressed: Int?
    private var requestedWidth: CGFloat = 204
    private var collapsed = false
    private var panelProgress: CGFloat = 1
    private var panelFrom: CGFloat = 1
    private var panelStart: CFTimeInterval = 0
    private var sidebarAnimating = false
    var isSidebarAnimating: Bool { sidebarAnimating }
    var sidebarWidth: CGFloat { panelProgress * requestedWidth }
    private lazy var icon = NSApp.applicationIconImage.cgImage(forProposedRect: nil, context: nil, hints: nil)
    private let version: String
    var appCount = 0 { didSet { refresh() } }
    var showingArtwork = false { didSet { refresh() } }
    var onSelect: (MainViewController.Item) -> Void = { _ in }
    var onResize: () -> Void = {}
    var onSidebarToggle: (CGFloat) -> Void = { _ in }
    var onToggleTheme: () -> Void = {}
    var onTab: (Int) -> Void = { _ in }
    var onProvider: (Int) -> Void = { _ in }
    var onImport: () -> Void = {}
    let importAnchor = NSView()
    private weak var field: NSSearchField?
    private var page = 1
    private(set) var cloudExpanded = false
    private var cloudReveal: CGFloat = 0
    private var cloudFrom: CGFloat = 0
    private var cloudStart: CFTimeInterval = 0
    private var store = false
    private var reveal: CGFloat = 0
    private var revealStart: CGFloat = 0
    private var transitionTime: CFTimeInterval = 0
    private var provider = 1
    private weak var header: GalleryHeader?

    override convenience init(frame: NSRect) {
        self.init(frame: frame, version: UpdaterManager.shared.currentVersion)
    }
    init(frame: NSRect, version: String) {
        self.version = version
        super.init(frame: frame)
        metal.isOpaque = false
        metal.framebufferOnly = false
        wantsLayer = true
        layer = metal
        focusRingType = .none

        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel("Navigation")
        importAnchor.setAccessibilityElement(false)
        addSubview(importAnchor)
        let center = NotificationCenter.default
        for name in [NSWindow.didResignKeyNotification, NSWindow.didBecomeKeyNotification,
                     NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification,
                     NSView.boundsDidChangeNotification, NSColor.systemColorsDidChangeNotification,
                     Self.artChanged, Self.posterChanged] {
            center.addObserver(self, selector: #selector(changed), name: name, object: nil)
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    weak var posterGallery: LibraryGallery?
    weak var storeBackdrop: StoreViewController?
    weak var toolbarFade: CAGradientLayer?
    private var backdrop: CGContext?
    private var lastInk: Int32 = -1
    private var dirtyBackdrop = true
    private var isPainting = false
    static let posterChanged = Notification.Name("MacsteamPosterChanged")
    static let artChanged = Notification.Name("MacsteamGalleryArtChanged")
    @objc private func changed(_ note: Notification) {
        guard let window else { return }
        var syncNow = false
        if let poster = note.object as? LibraryArtwork, poster.window === window {
            guard convert(poster.bounds,from:poster).minY < 96 else { return }
        } else if let header = note.object as? GalleryHeader, header.window === window {
            self.header = header
            if sidebarAnimating { return }
            syncNow = true
        } else if let clip = note.object as? NSClipView, clip.window === window {
            guard header?.isDescendant(of: clip) == true else { return }
            if sidebarAnimating { return }
            syncNow = true
        } else if let target = note.object as? NSWindow, target === window {
            if !window.isKeyWindow { cancelOperation(nil) }
        } else if note.name == NSColor.systemColorsDidChangeNotification {
        } else { return }
        dirtyBackdrop = true
        if syncNow {
            let now = CACurrentMediaTime()
            scrollBoostUntil = now + 0.14
            if !isPainting && bounds.width > 0 && now - lastSyncPaint >= (1.0 / 125.0) {
                paint(immediate: true)
            } else {
                setClockRate?(true)
                refresh()
            }
        } else {
            refresh()
        }
    }
    func toggleSidebar() {
        panelFrom = panelProgress
        panelStart = CACurrentMediaTime()
        collapsed.toggle()
        sidebarAnimating = true
        onSidebarToggle(collapsed ? 0 : requestedWidth)
        refresh()
    }
    private var lastFadeKey = -1
    private func updateToolbarFadeTone(dark: Bool, overHero: Bool) {
        guard let fade = toolbarFade else { return }
        let key = (dark ? 2 : 0) | (overHero ? 1 : 0)
        guard key != lastFadeKey else { return }
        lastFadeKey = key
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if dark {
            let base = NSColor(srgbRed: 0.05, green: 0.05, blue: 0.07, alpha: 1)
            fade.colors = [
                base.withAlphaComponent(0.72).cgColor,
                base.withAlphaComponent(0.44).cgColor,
                base.withAlphaComponent(0.14).cgColor,
                base.withAlphaComponent(0).cgColor,
            ]
        } else if overHero {
            let base = NSColor.black
            fade.colors = [
                base.withAlphaComponent(0.56).cgColor,
                base.withAlphaComponent(0.30).cgColor,
                base.withAlphaComponent(0.08).cgColor,
                base.withAlphaComponent(0).cgColor,
            ]
        } else {
            fade.colors = [
                NSColor.white.withAlphaComponent(0.74).cgColor,
                NSColor.white.withAlphaComponent(0.44).cgColor,
                NSColor.white.withAlphaComponent(0.14).cgColor,
                NSColor.white.withAlphaComponent(0).cgColor,
            ]
        }
        CATransaction.commit()
        dirtyBackdrop = true
    }

    func invalidateBackdrop() {
        lastFadeKey = -1
        dirtyBackdrop = true
        lastInk = -1
        refresh()
    }
    // Preserve the selected child when the disclosure is closed. The parent
    // temporarily carries its highlight until the group is opened again.
    var visibleDestinations: [(row: Int, item: MainViewController.Item)] {
        var items: [(Int, MainViewController.Item)] = [(1, .config(.apps))]
        for section in CloudSection.allCases where cloudExpanded || section == .storage {
            items.append((section.rawValue, .cloud(section)))
        }
        items += [(10, .steam), (11, .config(.settings))]
        return items
    }
    var visiblePage: Int {
        !cloudExpanded && CloudSection(rawValue: page) != nil ? CloudSection.storage.rawValue : page
    }
    func setCloudExpanded(_ open: Bool) {
        guard open != cloudExpanded else { return }
        cloudFrom = cloudReveal
        cloudStart = CACurrentMediaTime()
        cloudExpanded = open
        NSAccessibility.post(element: self, notification: .layoutChanged)
        refresh()
    }

    func showCloudSection(_ section: CloudSection) {
        guard page != section.rawValue else { return }
        page = section.rawValue
        NSAccessibility.post(element: self, notification: .selectedChildrenChanged)
        refresh()
    }

    func select(_ item: MainViewController.Item, reveal: Bool = true) {
        if case .cloud(let section) = item {
            if reveal || section != .storage { setCloudExpanded(true) }
            page = section.rawValue
        } else {
            guard let match = visibleDestinations.first(where: { $0.item == item }) else { return }
            page = match.row
        }
        onSelect(item)
        NSAccessibility.post(element: self, notification: .selectedChildrenChanged)
        refresh()
    }
    func sidebarRow(_ index: Int) -> NSRect { msSidebarRow(renderer, Int32(index)) }

    // GlassChrome draws the sidebar in Metal, so expose the same rows to
    // assistive technology without adding another pointer tracking layer.
    private final class SidebarElement: NSAccessibilityElement {
        let activate: @MainActor @Sendable () -> Void
        init(parent: NSView, row: Int, action: @escaping @MainActor @Sendable () -> Void) {
            self.activate = action
            super.init()
            setAccessibilityRole(.button)
            setAccessibilityEnabled(true)
            setAccessibilityParent(parent)
            setAccessibilityIdentifier("sidebar.\(row)")
        }
        override func accessibilityPerformPress() -> Bool {
            let action = activate
            Task { @MainActor in action() }
            return true
        }
        override func isAccessibilitySelectorAllowed(_ selector: Selector) -> Bool {
            selector == #selector(accessibilityPerformPress) || super.isAccessibilitySelectorAllowed(selector)
        }
    }
    private var sidebarElements: [Int: SidebarElement] = [:]
    override func accessibilityChildren() -> [Any]? {
        let other = super.accessibilityChildren() ?? []
        guard !collapsed, let window else { return other }
        var rows: [Any] = []
        func add(_ index: Int, _ label: String, _ rect: NSRect, disclosure: Bool = false) {
            let item = sidebarElements[index] ?? SidebarElement(parent: self, row: index) { [weak self] in
                guard let self, !self.collapsed else { return }
                if disclosure { self.setCloudExpanded(!self.cloudExpanded) }
                else { self.activateRow(index) }
            }
            sidebarElements[index] = item
            item.setAccessibilityLabel(label)
            item.setAccessibilityFrame(window.convertToScreen(convert(rect, to: nil)))
            if disclosure { item.setAccessibilityExpanded(cloudExpanded) }
            else { item.setAccessibilitySelected(visiblePage == index) }
            rows.append(item)
        }
        for (index, destination) in visibleDestinations {
            let rect = sidebarRow(index)
            guard !rect.isEmpty else { continue }
            let title: String
            switch destination {
            case .config(let section): title = section.title
            case .steam: title = "Steam"
            case .cloud(let section): title = section.title
            }
            if index == CloudSection.storage.rawValue {
                let (arrow, body) = rect.divided(atDistance: 30, from: .maxXEdge)
                add(index, title, body)
                add(90, cloudExpanded ? "Collapse Cloud Saves" : "Expand Cloud Saves", arrow, disclosure: true)
            } else {
                add(index, title, rect)
            }
        }
        return rows + other
    }

    private func activateRow(_ row: Int) {
        guard let destination = visibleDestinations.first(where: { $0.row == row }) else { return }
        if row == CloudSection.storage.rawValue, row == page {
            setCloudExpanded(!cloudExpanded)
        } else {
            select(destination.item)
        }
    }
    func configure(search: NSSearchField?, store: Bool, provider: Int) {
        if self.store != store {
            revealStart = reveal
            transitionTime = CACurrentMediaTime()
            dirtyBackdrop = true
        }
        if self.provider != provider {
            dirtyBackdrop = true
        }
        self.store = store
        self.provider = provider
        if field !== search {
            lastInk = -1
            NotificationCenter.default.removeObserver(self, name:NSControl.textDidChangeNotification, object:field)
            field?.removeFromSuperview()
            field = search
            if let search {
                (search.cell as? NSSearchFieldCell)?.searchButtonCell = nil
                search.isBordered = false
                search.isBezeled = false
                search.drawsBackground = false
                search.focusRingType = .none
                search.translatesAutoresizingMaskIntoConstraints = true
                search.controlSize = .regular
                search.font = .systemFont(ofSize: 14)
                search.alignment = .left
                search.placeholderString = ""
                NotificationCenter.default.addObserver(self, selector:#selector(searchChanged),
                    name:NSControl.textDidChangeNotification, object:search)
                search.maximumNumberOfLines = 1
                search.lineBreakMode = .byTruncatingTail
                addSubview(search)
            }
        }
        needsLayout = true
        refresh()
    }
    private var lastLayoutSize: NSSize = .zero
    override func layout() {
        super.layout()
        positionControls()
        if bounds.size != lastLayoutSize {
            lastLayoutSize = bounds.size
            dirtyBackdrop = true
        }
        refresh()
    }
    private func positionControls() {
        let w = bounds.width
        let add = 134 + (requestedWidth + 8 - 134) * panelProgress
        let toggle = 92 + (requestedWidth - 144) * panelProgress
        metrics.toggleX = Float(toggle)
        metrics.themeX = Float(toggle - 38)
        metrics.panelWidth = Float(requestedWidth)
        metrics.reveal = Float(reveal)
        // Keep the first group stationary while the provider slides in.
        let group = min(146, max(126, floor((w - add - 224) / 2)))
        let tabs = max(add + 44, min((w + sidebarWidth - group) / 2, w - 2 * group - 212))
        metrics.groupWidth = Float(group)
        let search = max(tabs + (group + 10) * (1 + reveal), w - 16 - min(324, w * 0.285))
        metrics.addX = Float(add)
        metrics.tabsX = Float(tabs)
        metrics.sourceX = Float(tabs + group + 10)
        metrics.searchX = Float(search)
        importAnchor.frame = NSRect(x: add, y: 16, width: 36, height: 36)
        if let field {
            let h = ceil(field.cell?.cellSize.height ?? 20)
            let rect = NSRect(x: search + 33, y: round(34 - h / 2), width: max(48, w - search - 57), height: h)
            if field.frame != rect { field.frame = rect }
        }
    }
    private var fieldMonitor: Any?
    private var fieldTimer: Timer?
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        invalidateClock?()
        invalidateClock = nil
        clockLink = nil
        setClockRate = nil
        scheduled = false
        if let fieldMonitor { NSEvent.removeMonitor(fieldMonitor); self.fieldMonitor = nil }
        fieldTimer?.invalidate()
        guard window != nil else { return }
        if #available(macOS 14, *) {
            let target = FrameTarget()
            target.view = self
            let link = displayLink(target:target,selector:#selector(FrameTarget.tick(_:)))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            link.isPaused = true
            link.add(to:.main,forMode:.common)
            var currentHigh = false
            clockLink = { active in
                if link.isPaused == active { link.isPaused = !active }
            }
            setClockRate = { high in
                guard currentHigh != high else { return }
                currentHigh = high
                link.preferredFrameRateRange = high
                    ? CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
                    : CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
            }
            // Invalidate link cleanly when removed from window via separate cleanup.
            invalidateClock = { link.invalidate() }
        }
        // The native field editor owns selection. Keep the library informed
        // even while AppKit runs its nested mouse-tracking loop.
        fieldMonitor = NSEvent.addLocalMonitorForEvents(matching:[.leftMouseDown]) { [weak self] event in
            guard let self, let window = self.window, event.window === window,
                  let field = self.field, field.frame.contains(self.convert(event.locationInWindow,from:nil)),
                  self.superview?.subviews.last === self else { return event }
            self.beginFieldTracking(event)
            return event
        }
        refresh()
    }
    private func beginFieldTracking(_ event: NSEvent) {
        fieldTimer?.invalidate()
        let p = convert(event.locationInWindow,from:nil)
        _ = msInput(renderer,1,Float(p.x),Float(p.y))
        refresh()
        let timer = Timer(timeInterval:1.0/90,repeats:true) { [weak self] timer in
            let tracking = MainActor.assumeIsolated {
                guard let self, let window = self.window, window.isKeyWindow else { return false }
                let p = self.convert(window.mouseLocationOutsideOfEventStream,from:nil)
                let down = NSEvent.pressedMouseButtons & 1 != 0
                _ = msInput(self.renderer,down ? 0 : 2,Float(p.x),Float(p.y))
                if self.clockLink == nil && RunLoop.current.currentMode == .eventTracking { self.paint(tracking:true) }
                else { self.refresh() }
                return down
            }
            if !tracking { timer.invalidate() }
        }
        fieldTimer = timer
        RunLoop.main.add(timer,forMode:.common)
    }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); dirtyBackdrop = true; refresh() }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); dirtyBackdrop = true; refresh() }
    func heroInput(_ event: NSEvent, type: Int32) -> Int32 {
        let p = convert(event.locationInWindow, from: nil)
        let result = msInput(renderer, type, Float(p.x), Float(p.y))
        refresh()
        return result
    }
    @objc private func searchChanged(_ note: Notification) { refresh() }
    private var invalidateClock: (() -> Void)?
    private func refresh() {
        guard window != nil else { return }
        // With CADisplayLink, unpausing is idempotent and cannot deadlock.
        if let clockLink {
            clockLink(true)
            return
        }
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async { [weak self] in self?.paint() }
    }
    static func providerProgress(elapsed: TimeInterval, reduceMotion: Bool) -> CGFloat {
        if reduceMotion { return 1 }
        return 1 - pow(1 - min(1, max(0, elapsed / 0.38)), 3)
    }
    private func drawToolbarFadeGradient(in context: CGContext, crop: NSRect, fade: CAGradientLayer) {
        guard let colors = fade.colors as? [CGColor], !colors.isEmpty else { return }
        let locations: [CGFloat] = (fade.locations?.map { CGFloat(truncating: $0) }) ?? [0, 0.45, 0.75, 1]
        guard let space = context.colorSpace,
              let gradient = CGGradient(colorsSpace: space, colors: colors as CFArray, locations: locations) else { return }
        let fadeH = fade.bounds.height > 0 ? fade.bounds.height : 116
        context.drawLinearGradient(gradient,
                                   start: CGPoint(x: crop.midX, y: crop.height),
                                   end: CGPoint(x: crop.midX, y: crop.height - fadeH),
                                   options: [])
    }

    private func paint(tracking: Bool = false, immediate: Bool = false) {
        guard !isPainting else { return }
        isPainting = true
        defer { isPainting = false }
        if !tracking { scheduled = false }
        guard let window, bounds.width > 0 else {
            clockLink?(false)
            return
        }
        let now = CACurrentMediaTime()
        lastSyncPaint = now
        let dt = min(0.033, max(0, now - lastTime))
        lastTime = now
        let reduce = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let targetPanel: CGFloat = collapsed ? 0 : 1
        let progress = reduce ? 1 : min(1, max(0, (now - panelStart) / 0.30))
        let eased = 1 - pow(1 - progress, 3.2)
        let next = progress >= 1 ? targetPanel : (panelFrom + (targetPanel - panelFrom) * eased)
        let wasAnimating = sidebarAnimating
        sidebarAnimating = progress < 1 && abs(next - targetPanel) > 0.0005
        if panelProgress != next || wasAnimating != sidebarAnimating {
            panelProgress = sidebarAnimating ? next : targetPanel
            onResize()
            if wasAnimating && !sidebarAnimating {
                dirtyBackdrop = true
            }
        }
        let fraction = Self.providerProgress(elapsed: now - transitionTime, reduceMotion: reduce)
        reveal = revealStart + ((store ? 1 : 0) - revealStart) * fraction
        positionControls()
        var accent = NSColor.systemBlue
        effectiveAppearance.performAsCurrentDrawingAppearance {
            accent = NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? .systemBlue
        }
        metrics.accentR = Float(accent.redComponent)
        metrics.accentG = Float(accent.greenComponent)
        metrics.accentB = Float(accent.blueComponent)
        metrics.width = Float(bounds.width)
        metrics.height = Float(bounds.height)
        metal.contentsScale = window.backingScaleFactor
        metrics.scale = Float(metal.contentsScale)
        metrics.sidebar = Float(sidebarWidth)
        let cloudProgress = reduce ? 1 : min(1, max(0, (now - cloudStart) / 0.22))
        let target: CGFloat = cloudExpanded ? 1 : 0
        cloudReveal = cloudProgress == 1 ? target : cloudFrom + (target - cloudFrom) * (1 - pow(1 - cloudProgress, 3))
        metrics.cloudReveal = Float(cloudReveal)
        metrics.cloudExpanded = cloudExpanded ? 1 : 0
        metrics.page = Int32(page)
        metrics.apps = page == 1 ? 1 : 0
        metrics.active = window.isKeyWindow ? 1 : 0
        metrics.fullscreen = window.styleMask.contains(.fullScreen) ? 1 : 0
        metrics.dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? 1 : 0
        metrics.store = store ? 1 : 0
        metrics.provider = Int32(provider)
        metrics.count = Int32(appCount)
        metrics.reduceMotion = reduce ? 1 : 0
        var dissolving = false
        metrics.heroH = 0
        if page == 1, let header, header.window === window, header.showsHero {
            metrics.heroY = Float(convert(.zero as NSPoint, from: header).y)
            metrics.heroH = Float(header.heroHeight)
            metrics.arrows = header.visibleArrows ? 1 : 0
            metrics.shortcuts = header.visibleShortcuts
            dissolving = header.updateDissolve(at:now) > 0
        }
        updateToolbarFadeTone(dark: metrics.dark != 0, overHero: metrics.heroH > 0 && metrics.heroY + metrics.heroH > 52)
        // Reuse the RGBA backing store in quantized height buckets so hero scrolling
        // never reallocates CGBitmapContext on every single pixel.
        var changed: CGContext?
        if page != 1 {
            backdrop = nil
            metrics.backdropH = 0
        } else if dirtyBackdrop || backdrop == nil || dissolving {
            let rawHeight = min(bounds.height, max(76, ceil(CGFloat(metrics.heroY + metrics.heroH)) + 8))
            let height = rawHeight <= 80 ? 80 : min(bounds.height, ceil(rawHeight / 64) * 64)
            let sampleScale: CGFloat = window.backingScaleFactor > 1 ? 1.5 : 1.0
            let w = max(2, Int((bounds.width * sampleScale).rounded()))
            let h = max(2, Int((height * sampleScale).rounded()))
            let crop = NSRect(x: 0, y: 0, width: CGFloat(w) / sampleScale, height: CGFloat(h) / sampleScale)
            metrics.backdropH = Float(crop.height)
            if let content = superview?.subviews.first, content !== self, let layer = content.layer {
                if backdrop?.width != w || backdrop?.height != h {
                    backdrop = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!,
                        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue)
                }
                if let context = backdrop {
                    let region = content.convert(crop, from: self)
                    context.saveGState()
                    context.scaleBy(x: sampleScale, y: sampleScale)
                    var bgColor = NSColor.textBackgroundColor.cgColor
                    effectiveAppearance.performAsCurrentDrawingAppearance {
                        bgColor = NSColor.textBackgroundColor.cgColor
                    }
                    context.setFillColor(bgColor)
                    context.fill(crop)
                    if let fade = toolbarFade, !fade.isHidden,
                       (posterGallery?.drawToolbarBackdrop(in: context, chrome: self, crop: crop, scale: sampleScale) == true ||
                        storeBackdrop?.drawToolbarBackdrop(in: context, chrome: self, crop: crop, scale: sampleScale) == true) {
                        drawToolbarFadeGradient(in: context, crop: crop, fade: fade)
                    } else {
                        context.saveGState()
                        context.translateBy(x: -region.minX, y: -region.minY)
                        layer.render(in: context)
                        context.restoreGState()
                        if let fade = toolbarFade, !fade.isHidden {
                            drawToolbarFadeGradient(in: context, crop: crop, fade: fade)
                        }
                    }
                    context.restoreGState()
                    changed = context
                }
            }
            dirtyBackdrop = dissolving
        }
        metrics.showHint = (field?.currentEditor()?.string ?? field?.stringValue ?? "").isEmpty ? 1 : 0
        msDraw(renderer, metrics, changed, icon, version, Float(dt))
        let ink = msSearchInk(renderer)
        if let field, lastInk != ink || field.appearance == nil {
            lastInk = ink
            let light = ink & 1 != 0
            let color:NSColor = light ? .white : .black
            field.appearance = NSAppearance(named: light ? .darkAqua : .aqua)
            field.textColor = color
            if let editor = field.currentEditor() as? NSTextView {
                editor.textColor = color
                editor.insertionPointColor = color
            }
        }
        if tracking { return }
        let scrolling = now < scrollBoostUntil
        let keepRunning = dissolving || dirtyBackdrop || msMoving(renderer) != 0 || fraction < 1 || sidebarAnimating || cloudProgress < 1
        setClockRate?(sidebarAnimating || fraction < 1 || scrolling || cloudProgress < 1)
        if keepRunning {
            if let clockLink {
                clockLink(true)
            } else if !scheduled {
                scheduled = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.008) { [weak self] in self?.paint() }
            }
        } else {
            clockLink?(false)
            if !scrolling { msReleaseScratch(renderer) }
        }
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard tracking == nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self)
        tracking = area
        addTrackingArea(area)
    }
    private func control(_ p: NSPoint) -> Int {
        if (16...52).contains(p.y) {
            if !collapsed && sidebarWidth > 96 {
                let theme = CGFloat(metrics.themeX)
                if (theme...theme+32).contains(p.x) { return 9 }
            }
            let toggle = CGFloat(metrics.toggleX)
            if (toggle...toggle+34).contains(p.x) { return 1 }
            if page == 1 {
                if importAnchor.frame.contains(p) { return 2 }
                let tx = p.x - CGFloat(metrics.tabsX)
                let width = CGFloat(metrics.groupWidth)
                if (0..<width).contains(tx) { return tx < width / 2 ? 3 : 4 }
                let sx = p.x - CGFloat(metrics.sourceX)
                if store && (0..<width).contains(sx) { return sx < width / 2 ? 5 : 6 }
                if p.x >= CGFloat(metrics.searchX) { return 7 }
            }
        }
        if !collapsed && abs(p.x - sidebarWidth + 34) < 16 && abs(bounds.height - p.y - 44) < 16 { return 8 }
        return 0
    }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let p = convert(point, from: superview)
        guard bounds.contains(p) else { return nil }
        if let field, field.frame.contains(p) { return field }
        return p.y < 52 || (!collapsed && p.x <= sidebarWidth + 3) ? self : nil
    }
    @discardableResult private func send(_ event: NSEvent, type: Int32) -> NSPoint {
        let p = convert(event.locationInWindow, from: nil)
        let result = msInput(renderer, type, Float(p.x), Float(p.y))
        switch result {
        case 90: setCloudExpanded(!cloudExpanded)
        case 100...111: activateRow(Int(result) - 100)
        case 20, 21: if store != (result == 21) { onTab(Int(result)-20) }
        case 22, 23: if provider != Int(result)-22 { onProvider(Int(result)-22) }
        case 10: window?.performClose(nil)
        case 11: window?.miniaturize(nil)
        case 12: event.modifierFlags.contains(.option) ? window?.zoom(nil) : window?.toggleFullScreen(nil)
        default: break
        }
        if result != -2 || type != 0 || msMoving(renderer) != 0 {
            refresh()
        }
        return p
    }
    private var trackingChrome = false
    override func mouseMoved(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        let hero = CGFloat(metrics.heroY + metrics.heroH)
        let inside = p.y < 52 || p.x < sidebarWidth ||
            (metrics.heroH > 0 && p.x > bounds.width - 270 && (hero-62...hero-20).contains(p.y))
        if inside || trackingChrome { send(e, type: 0) }
        trackingChrome = inside
    }
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 53:
            if pressed != nil || resizeOrigin != nil { cancelOperation(nil) }
            else { super.keyDown(with: event) }
        case 123 where !collapsed && CloudSection(rawValue: page) != nil:
            if visiblePage != CloudSection.storage.rawValue { select(.cloud(.storage)) }
            else { setCloudExpanded(false) }
        case 124 where !collapsed && CloudSection(rawValue: page) != nil:
            if !cloudExpanded { setCloudExpanded(true) }
            else if page == CloudSection.storage.rawValue { select(.cloud(.library)) }
        case 125 where !collapsed, 126 where !collapsed:
            let pages = visibleDestinations
            guard let index = pages.firstIndex(where: { $0.row == visiblePage }) else { return }
            let next = index + (event.keyCode == 125 ? 1 : -1)
            guard pages.indices.contains(next) else { return }
            select(pages[next].item, reveal: false)
        case 36 where !collapsed, 49 where !collapsed:
            activateRow(visiblePage)
        default: super.keyDown(with: event)
        }
    }
    override func mouseExited(with e: NSEvent) { send(e, type: 0) }
    override func mouseDown(with e: NSEvent) {
        window?.makeFirstResponder(self)
        let p = send(e, type: 1)
        pressed = control(p)
        if !collapsed && abs(p.x-sidebarWidth) <= 3 && p.y > 52 {
            resizeOrigin = (p.x, requestedWidth)
        } else if pressed == 0 && p.y < 52 && p.x > 86 {
            cancelOperation(nil)
            if e.clickCount == 2 { window?.zoom(nil) } else { window?.performDrag(with: e) }
        }
    }
    override func mouseDragged(with e: NSEvent) {
        let p = send(e, type: 0)
        if let (x, width) = resizeOrigin {
            requestedWidth = min(240, max(204, width + p.x - x))
            onResize()
            needsLayout = true
        }
    }
    override func mouseUp(with e: NSEvent) {
        let p = send(e, type: 2)
        defer { pressed = nil; resizeOrigin = nil }
        guard let pressed, resizeOrigin == nil else { return }
        let released = control(p)
        guard released == pressed else { return }
        switch pressed {
        case 1:
            toggleSidebar()
        case 2: onImport()
        case 7: window?.makeFirstResponder(field)
        case 8: if UpdaterManager.shared.canCheckForUpdates { UpdaterManager.shared.checkForUpdates() }
        case 9: onToggleTheme()
        default: break
        }
    }
    override func cancelOperation(_ sender: Any?) {
        if let origin = resizeOrigin { requestedWidth = origin.1; onResize(); needsLayout = true }
        fieldTimer?.invalidate()
        resizeOrigin = nil
        pressed = nil
        _ = msInput(renderer, 3, -100, -100)
        refresh()
    }
}
