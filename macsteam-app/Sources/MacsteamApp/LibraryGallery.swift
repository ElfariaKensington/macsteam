import AppKit
import CoreText
import ImageIO

// Keep recent decoded covers across item reuse, separate from the disk cache.
final class LibraryArtwork: NSView {
    private static let covers: NSCache<NSNumber, CGImage> = {
        let cache = NSCache<NSNumber, CGImage>()
        cache.totalCostLimit = 20 * 1024 * 1024
        cache.countLimit = 48
        return cache
    }()
    var hasFullCover: Bool { loaded }
    var currentCGImage: CGImage? {
        guard let contents = picture.contents,
              CFGetTypeID(contents as CFTypeRef) == CGImage.typeID else { return nil }
        return (contents as! CGImage)
    }
    fileprivate var outgoingCGImage: (CGImage, Float)? {
        guard let outgoing, let contents = outgoing.contents,
              CFGetTypeID(contents as CFTypeRef) == CGImage.typeID else { return nil }
        return ((contents as! CGImage), outgoing.opacity)
    }
    private let picture = CALayer()
    private var outgoing: CALayer?
    private var fadeStart: CFTimeInterval = 0
    func updateDissolve(at time: CFTimeInterval) -> Float {
        guard let outgoing else { return 0 }
        let t = Float(min(1,max(0,(time-fadeStart)/0.38)))
        let opacity = 1-t*t*(3-2*t)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        outgoing.opacity = opacity
        if t >= 1 { outgoing.removeFromSuperlayer(); self.outgoing = nil }
        CATransaction.commit()
        return opacity
    }
    private let placeholder = NSImageView()
    var actionVisible = false {
        didSet { placeholder.isHidden = actionVisible || picture.contents != nil }
    }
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
        outgoing?.frame = bounds
        CATransaction.commit()
        placeholder.frame = bounds
    }

    func display(_ id: Int, hero: Bool, header: @autoclosure () -> NSImage?,
                 deferredFallback: (@MainActor () -> NSImage?)? = nil) {
        if currentID != id {
            request?.cancel()
            currentID = id
            loaded = false
            fallback = nil
            if !hero, let cached = Self.covers.object(forKey: NSNumber(value:id)) {
                loaded = true
                picture.contentsGravity = .resizeAspectFill
                picture.contents = cached
                placeholder.isHidden = true
                NotificationCenter.default.post(name:GlassChromeView.posterChanged, object:self)
                return
            }
            picture.contents = nil
            placeholder.isHidden = actionVisible
            request = Task { [weak self] in
                // Skip transient cells during a fast scroll. Decoded covers above never wait.
                if !hero {
                    do { try await Task.sleep(for: .milliseconds(32)) } catch { return }
                }
                let image = await SteamStoreClient.shared.decodeLibraryArt(id, hero: hero)
                guard !Task.isCancelled, let self, self.currentID == id else { return }
                if let image {
                    if !hero {
                        Self.covers.setObject(image, forKey:NSNumber(value:id), cost:image.bytesPerRow * image.height)
                    }
                    self.loaded = true
                    self.picture.contentsGravity = .resizeAspectFill
                    self.picture.contents = image
                    self.placeholder.isHidden = true
                    NotificationCenter.default.post(name:GlassChromeView.posterChanged,object:self)
                } else if !self.loaded, let fb = deferredFallback?(), self.fallback !== fb {
                    self.fallback = fb
                    self.picture.contentsGravity = hero ? .resizeAspectFill : .resizeAspect
                    self.picture.contents = fb.cgImage(forProposedRect: nil, context: nil, hints: nil)
                    self.placeholder.isHidden = true
                    NotificationCenter.default.post(name:GlassChromeView.posterChanged,object:self)
                }
            }
        }
        if !loaded, let header = header(), fallback !== header {
            fallback = header
            picture.contentsGravity = hero ? .resizeAspectFill : .resizeAspect
            picture.contents = header.cgImage(forProposedRect: nil, context: nil, hints: nil)
            placeholder.isHidden = true
        }
    }

    func replaceHero(_ image: CGImage?, transition: CATransition?) {
        outgoing?.removeFromSuperlayer()
        outgoing = nil
        if transition != nil, let old = picture.contents, image != nil {
            let previous = CALayer()
            previous.frame = picture.frame
            previous.contentsGravity = .resizeAspectFill
            previous.contents = old
            layer?.insertSublayer(previous,above: picture)
            outgoing = previous
            fadeStart = CACurrentMediaTime()
        }
        picture.contentsGravity = .resizeAspectFill
        picture.contents = image
        placeholder.isHidden = image != nil
    }

    func cancel() {
        request?.cancel()
        currentID = nil
    }

    func clearCover() {
        cancel()
        picture.contents = nil
        loaded = false
        fallback = nil
        placeholder.isHidden = actionVisible
    }
}

extension SteamStoreClient {
    nonisolated func decodeLibraryArt(_ id: Int, hero: Bool) async -> CGImage? {
        let info = await artworkInfo(for: id)
        let file = hero ? "library_hero.jpg" : "library_600x900.jpg"
        let path = (hero ? info?.heroPath : info?.coverPath) ?? file
        let root = "https://shared.fastly.steamstatic.com/store_item_assets/steam/apps/\(id)/"
        var candidates = path == file ? [file] : [path, file]
        if hero { candidates.append("header.jpg") }
        let maxPx = hero ? 2400 : 480
        for name in candidates {
            guard !Task.isCancelled else { break }
            guard let data = await imageData(for: root + name), !Task.isCancelled,
                  let source = CGImageSourceCreateWithData(data as CFData, nil) else { continue }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPx
            ]
            if let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                return image
            }
        }
        return nil
    }
}

// Direct CoreGraphics + CoreText backdrop rasterizer shared by Library and Store tiles.
// Eliminates per-tile CALayer.render / _NSDrawTextCell overhead and draws at exact
// device-pixel alignment so scrolling takes CoreGraphics's CGBlt_copyBytes fast path.
@MainActor
enum PosterBackdropCache {
    private static let cache: NSCache<NSString, CGImage> = {
        let c = NSCache<NSString, CGImage>()
        c.totalCostLimit = 8 * 1024 * 1024
        c.countLimit = 40
        return c
    }()

    private static let placeholderFill = CGColor(srgbRed: 0.16, green: 0.22, blue: 0.32, alpha: 1)
    private static let titleFont = NSFont.systemFont(ofSize: 13, weight: .semibold)
    private static let titleBoldFont = NSFont.systemFont(ofSize: 13, weight: .bold)
    private static let subtitleFont = NSFont.systemFont(ofSize: 12, weight: .regular)

    fileprivate static func drawTruncatedLine(_ text: String, font: NSFont, color: NSColor,
                                              x: CGFloat, baselineY: CGFloat, maxWidth: CGFloat,
                                              in ctx: CGContext) {
        guard !text.isEmpty, maxWidth > 1 else { return }
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attrs))
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        let drawLine: CTLine
        if width > maxWidth {
            let token = CTLineCreateWithAttributedString(NSAttributedString(string: "\u{2026}", attributes: attrs))
            drawLine = CTLineCreateTruncatedLine(line, Double(maxWidth), .end, token) ?? line
        } else {
            drawLine = line
        }
        ctx.saveGState()
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: x, y: baselineY)
        CTLineDraw(drawLine, ctx)
        ctx.restoreGState()
    }

    static func drawTile(in context: CGContext, dest: NSRect, scale: CGFloat,
                         appearance: NSAppearance, cacheID: Int?,
                         cover: CGImage?, aspectFill: Bool, dimAlpha: CGFloat,
                         title: String, titleBold: Bool, subtitle: String) -> Bool {
        guard dest.width > 0, dest.height > 0 else { return false }
        let s = scale > 0 ? scale : 1
        let px = (dest.minX * s).rounded()
        let py = (dest.minY * s).rounded()
        let pw = max(1, Int((dest.width * s).rounded()))
        let ph = max(1, Int((dest.height * s).rounded()))
        let aligned = CGRect(x: px / s, y: py / s, width: CGFloat(pw) / s, height: CGFloat(ph) / s)
        let cacheable = (cacheID ?? 0) > 0 && cover != nil && aspectFill && dimAlpha <= 0.001
        let key: NSString? = cacheable
            ? "\(cacheID!):\(pw)x\(ph):\(appearance.name.rawValue):\(titleBold ? 1 : 0):\(title):\(subtitle)" as NSString
            : nil
        if let key, let cached = cache.object(forKey: key) {
            context.draw(cached, in: aligned)
            return true
        }

        var primaryColor = NSColor.labelColor
        var secondaryColor = NSColor.secondaryLabelColor
        appearance.performAsCurrentDrawingAppearance {
            if let resolved = NSColor.labelColor.usingColorSpace(.sRGB) { primaryColor = resolved }
            if let resolved = NSColor.secondaryLabelColor.usingColorSpace(.sRGB) { secondaryColor = resolved }
        }

        let tw = aligned.width, th = aligned.height
        let renderTile: (CGContext) -> Void = { ctx in
            let coverH = max(0, th - 49)
            if coverH > 0 {
                let coverRect = CGRect(x: 0, y: th - coverH, width: tw, height: coverH)
                let r = min(12, coverRect.width * 0.5, coverRect.height * 0.5)
                ctx.saveGState()
                ctx.addPath(CGPath(roundedRect: coverRect, cornerWidth: r, cornerHeight: r, transform: nil))
                ctx.clip()
                ctx.setFillColor(placeholderFill)
                ctx.fill(coverRect)
                if let cover {
                    let iw = CGFloat(cover.width), ih = CGFloat(cover.height)
                    if iw > 0, ih > 0 {
                        let fit = aspectFill
                            ? max(coverRect.width / iw, coverRect.height / ih)
                            : min(coverRect.width / iw, coverRect.height / ih)
                        let dw = iw * fit, dh = ih * fit
                        let imgRect = CGRect(x: coverRect.midX - dw * 0.5,
                                             y: coverRect.midY - dh * 0.5,
                                             width: dw, height: dh)
                        ctx.draw(cover, in: imgRect)
                    }
                }
                if dimAlpha > 0.001 {
                    ctx.setFillColor(CGColor(gray: 0, alpha: dimAlpha))
                    ctx.fill(coverRect)
                }
                ctx.restoreGState()
            }
            if th > coverH + 12 {
                drawTruncatedLine(title, font: titleBold ? titleBoldFont : titleFont,
                                  color: primaryColor, x: 1, baselineY: th - coverH - 23,
                                  maxWidth: max(1, tw - 2), in: ctx)
            }
            if th > coverH + 30 {
                drawTruncatedLine(subtitle, font: subtitleFont,
                                  color: secondaryColor, x: 1, baselineY: th - coverH - 41,
                                  maxWidth: max(1, tw - 2), in: ctx)
            }
        }

        if let key, let space = context.colorSpace,
           let off = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: 0,
                               space: space, bitmapInfo: context.bitmapInfo.rawValue) {
            off.scaleBy(x: s, y: s)
            renderTile(off)
            if let image = off.makeImage() {
                cache.setObject(image, forKey: key, cost: image.bytesPerRow * image.height)
                context.draw(image, in: aligned)
                return true
            }
        }

        context.saveGState()
        context.translateBy(x: aligned.minX, y: aligned.minY)
        renderTile(context)
        context.restoreGState()
        return true
    }
}

@MainActor
protocol HoverPoster: AnyObject {
    var coverFrame: NSRect { get }
    var hoverCursor: NSCursor? { get }
    func setHovered(_ active: Bool)
}

extension HoverPoster {
    var hoverCursor: NSCursor? { nil }
}

// Layout and cell reuse can generate enter events without any pointer movement.
// Only a real mouse move may reveal a poster action.
class PosterCollectionView: NSCollectionView {
    private weak var hovered: HoverPoster?
    private var appliedHoverCursor = false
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

    func syncHoverCursor() {
        guard window?.isKeyWindow == true else {
            if appliedHoverCursor {
                appliedHoverCursor = false
                NSCursor.arrow.set()
            }
            return
        }
        if let cursor = hovered?.hoverCursor {
            appliedHoverCursor = true
            cursor.set()
        } else if appliedHoverCursor {
            appliedHoverCursor = false
            NSCursor.arrow.set()
        }
    }

    func showHover(on poster: HoverPoster?, at index: Int? = nil) {
        if let poster, hovered === poster { return }
        previewTask?.cancel()
        previewTask = nil
        hovered?.setHovered(false)
        hovered = poster
        hovered?.setHovered(true)
        syncHoverCursor()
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

final class GalleryActionsController: NSViewController {
    private weak var list: AppCardListView?
    private let appID: Int
    weak var popover: GlassPopover?
    init(list: AppCardListView, appID: Int) {
        self.list = list
        self.appID = appID
        super.init(nibName:nil,bundle:nil)
    }
    required init?(coder:NSCoder) { fatalError() }
    override func loadView() {
        let surface = GlassSurface(frame:NSRect(x:0,y:0,width:226,height:260))
        surface.kind = 7
        surface.label = list?.displayName(for:appID) ?? ""
        surface.enabled = (1...0xffffff).contains(appID) && appID != 480
        view = surface
    }
    func choose(_ index: Int) {
        popover?.close()
        switch index {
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

private final class LibraryPosterButton: NSButton {
    private(set) var pressModifiers: NSEvent.ModifierFlags = []

    override func mouseDown(with event: NSEvent) {
        pressModifiers = event.modifierFlags
        defer { pressModifiers = [] }
        super.mouseDown(with: event)
    }
}

private final class PosterItem: NSCollectionViewItem, HoverPoster {
    var coverFrame: NSRect { cover.frame }
    private let cover = LibraryArtwork(radius: 12)
    private let label = NSTextField(labelWithString: "")
    private let subtitle = NSTextField(labelWithString: "")
    var onClick: ((Int, NSEvent.ModifierFlags) -> Bool)?
    private let actionButton = LibraryPosterButton(frame: .zero)
    private let check = NSImageView()
    var selecting = false {
        didSet { if oldValue != selecting { updateSelection() } }
    }
    private let shade = NSView()
    private let tile = PosterView()
    private weak var list: AppCardListView?
    private var popover: GlassPopover?
    private var pointerInside = false
    private var showingActions = false
    private(set) var id: Int?

    func sample(in context: CGContext, at rect: NSRect, scale: CGFloat = 1) -> Bool {
        guard rect.width > 0, rect.height > 0 else { return false }
        let dim = showingActions ? 0.32 * shade.alphaValue : 0
        return PosterBackdropCache.drawTile(
            in: context,
            dest: rect,
            scale: scale,
            appearance: tile.effectiveAppearance,
            cacheID: id,
            cover: cover.currentCGImage,
            aspectFill: cover.hasFullCover,
            dimAlpha: dim,
            title: label.stringValue,
            titleBold: isSelected,
            subtitle: subtitle.stringValue
        )
    }

    override var isSelected: Bool {
        didSet { updateSelection() }
    }

    private func updateSelection() {
        let checked = selecting && isSelected
        label.font = .systemFont(ofSize: 13, weight: isSelected ? .bold : .semibold)
        check.isHidden = !selecting
        check.image = checked ? NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil) : nil
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        cover.layer?.borderWidth = checked ? 3 : 0
        cover.layer?.borderColor = NSColor.controlAccentColor.cgColor
        check.layer?.backgroundColor = (checked ? NSColor.controlAccentColor : NSColor.black.withAlphaComponent(0.38)).cgColor
        CATransaction.commit()
        actionButton.setAccessibilityRole(selecting ? .checkBox : .button)
        actionButton.setAccessibilityLabel((selecting ? "Select " : "Actions for ") + label.stringValue)
        actionButton.setAccessibilityValue(selecting ? NSNumber(value: checked) : nil)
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
        check.setAccessibilityElement(false)
        check.wantsLayer = true
        check.layer?.cornerRadius = 11
        check.layer?.borderWidth = 1.5
        check.layer?.borderColor = NSColor.white.cgColor
        check.layer?.shadowColor = NSColor.black.cgColor
        check.layer?.shadowOpacity = 0.28
        check.layer?.shadowRadius = 3
        check.layer?.shadowOffset = CGSize(width: 0, height: -1)
        check.contentTintColor = .white
        check.symbolConfiguration = .init(pointSize: 12, weight: .bold)
        actionButton.title = ""
        actionButton.focusRingType = .none
        actionButton.isBordered = false
        actionButton.isTransparent = true
        actionButton.target = self
        actionButton.action = #selector(clickPoster)
        [cover, shade, label, subtitle, check, actionButton].forEach { tile.addSubview($0) }
        updateSelection()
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
        check.frame = NSRect(x: w - 32, y: 10, width: 22, height: 22)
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
        updateSelection()
        subtitle.stringValue = node.dlc.isEmpty ? "App ID \(appID)" : "\(node.dlc.count) DLC"
        cover.display(appID, hero: false, header: list.cachedImage(for: appID),
                      deferredFallback: { [weak list] in list?.image(for: appID) })
    }

    @objc private func clickPoster() {
        guard let id, let list, popover?.isShown != true else { return }
        if onClick?(id, actionButton.pressModifiers) == true { return }
        let panel = GlassPopover()
        let content = GalleryActionsController(list: list, appID: id)
        content.popover = panel
        panel.contentViewController = content
        panel.onClose = { [weak self] in
            self?.popover = nil
            self?.updateActionsVisibility()
        }
        popover = panel
        updateActionsVisibility()
        panel.show(relativeTo: cover.bounds, of: cover, preferredEdge: .maxX)
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        popover?.close()
        popover = nil
        setHovered(false)
        selecting = false
        onClick = nil
        cover.cancel()
        id = nil
    }
}

final class HeroButton: NSButton {
    var chromeID = 0
    private var tracking: NSTrackingArea?
    @discardableResult private func forward(_ event: NSEvent, _ type: Int32) -> Bool {
        let bar = window?.contentView?.subviews.compactMap { $0 as? GlassChromeView }.first
        return bar?.heroInput(event, type: type) == Int32(30 + chromeID)
    }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard tracking == nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [.activeInKeyWindow,.mouseEnteredAndExited,.inVisibleRect], owner: self)
        tracking = area
        addTrackingArea(area)
    }
    override func mouseEntered(with event: NSEvent) { forward(event,0) }
    override func mouseExited(with event: NSEvent) { forward(event,0) }
    override func mouseDown(with event: NSEvent) { if isEnabled { forward(event,1) } }
    override func mouseDragged(with event: NSEvent) { forward(event,0) }
    override func mouseUp(with event: NSEvent) {
        if forward(event,2), isEnabled { sendAction(action,to:target) }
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
    var loadHero: @MainActor (Int) async -> CGImage? = { await SteamStoreClient.shared.decodeLibraryArt($0, hero: true) }
    private static let heroes: NSCache<NSNumber, CGImage> = {
        let cache = NSCache<NSNumber, CGImage>()
        cache.totalCostLimit = 20 * 1024 * 1024
        cache.countLimit = 2
        return cache
    }()
    private static let heroPlaceholderFill = CGColor(srgbRed: 0.16, green: 0.22, blue: 0.32, alpha: 1)
    private static let headingFont = NSFont.systemFont(ofSize: 20, weight: .bold)
    private static let showAllFont = NSFont.systemFont(ofSize: 13, weight: .regular)
    private let shade = CAGradientLayer()
    private let title = NSTextField(labelWithString: "")
    private let details = NSTextField(labelWithString: "")
    private let heading = NSTextField(labelWithString: "")
    private let showAll = GlassButton()
    private let selectGames = GlassButton()
    var onSelectGames: (() -> Void)? {
        didSet { selectGames.isHidden = onSelectGames == nil || selecting }
    }
    var selecting = false {
        didSet { selectGames.isHidden = onSelectGames == nil || selecting }
    }
    private var arrows: [NSButton] = []
    private var shortcuts: [NSButton] = []
    private weak var list: AppCardListView?
    private var appID: Int?
    private var countTask: Task<Void, Never>?
    private var achievementCount: Int?
    private var metadata = ""
    var leading: CGFloat = 0
    var heroHeight: CGFloat = 0
    func updateDissolve(at time: CFTimeInterval) -> Float { banner.updateDissolve(at: time) }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { NotificationCenter.default.post(name: GlassChromeView.artChanged, object: self) }
    }
    var showsHero: Bool { !isHidden && !banner.isHidden && heroHeight > 0 }
    var hasCatalog = true {
        didSet {
            heading.isHidden = !hasCatalog
            showAll.isHidden = !hasCatalog
        }
    }
    var visibleArrows: Bool { arrows.first?.isHidden == false }
    var visibleShortcuts: Int32 {
        shortcuts.enumerated().reduce(0) { $0 | ($1.element.isHidden ? 0 : 1 << $1.offset) }
    }
    var onStep: ((Int) -> Void)?
    var onAll: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        // One full-width banner continues behind the floating sidebar.
        addSubview(banner)
        banner.layer?.addSublayer(shade)
        title.wantsLayer = true
        details.wantsLayer = true
        title.textColor = .white
        title.lineBreakMode = .byTruncatingTail
        details.textColor = .white
        details.font = .systemFont(ofSize: 13, weight: .medium)
        details.lineBreakMode = .byTruncatingTail
        heading.font = Self.headingFont
        showAll.glassKind = 9
        showAll.focusRingType = .none
        showAll.isBordered = false
        showAll.contentTintColor = .controlAccentColor
        showAll.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)
        showAll.imagePosition = .imageTrailing
        showAll.target = self
        showAll.action = #selector(toggleAll)
        selectGames.title = "Select"
        selectGames.applyCapsuleStyle()
        selectGames.target = self
        selectGames.action = #selector(beginSelection)
        selectGames.isHidden = true
        selectGames.toolTip = "Select games to remove. You can also Command-click or Shift-click games."
        selectGames.setAccessibilityLabel("Select games")
        [title, details, heading, showAll, selectGames].forEach { addSubview($0) }
        for delta in [-1, 1] {
            let label = delta < 0 ? "Previous game" : "Next game"
            let symbol = delta < 0 ? "chevron.left" : "chevron.right"
            let b = HeroButton(image: NSImage(systemSymbolName: symbol, accessibilityDescription: label)!,
                             target: self, action: #selector(step(_:)))
            b.focusRingType = .none
            b.isBordered = false
            b.imagePosition = .noImage
            b.title = ""
            b.setAccessibilityLabel(label)
            b.appearance = NSAppearance(named: .darkAqua)
            b.controlSize = .large
            b.chromeID = delta < 0 ? 4 : 5
            b.tag = delta
            b.toolTip = label
            addSubview(b)
            arrows.append(b)
        }
        for (i, pair) in [("trophy", "Achievements"), ("network", "OnlineFix"), ("cross.case", "Game Fixes")].enumerated() {
            let b = HeroButton(image: NSImage(systemSymbolName: pair.0, accessibilityDescription: pair.1)!,
                             target: self, action: #selector(openAction(_:)))
            b.focusRingType = .none
            b.isBordered = false
            b.imagePosition = .noImage
            b.title = ""
            b.setAccessibilityLabel(pair.1)
            b.appearance = NSAppearance(named: .darkAqua)
            b.controlSize = .large
            b.chromeID = i + 1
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
        let height = !artwork ? 0 : GalleryHeader.height(for: w)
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

    func updateLeadingOnly(_ left: CGFloat) {
        leading = left
        let x = left + 28, right = bounds.width - 28
        let h = heroHeight, w = max(1, right - x - 110)
        let showShortcuts = !storeMode && w >= 400 && !banner.isHidden
        title.frame = NSRect(x: x - 2, y: h - (w < 390 ? 81 : 91), width: w, height: 44)
        details.frame = NSRect(x: x - 1, y: h - 42, width: showShortcuts ? w - 145 : w, height: 20)
        heading.frame = NSRect(x: x - 2, y: bounds.height - 44, width: w, height: 27)
    }

    private var cachedHeroBackdrop: (id: ObjectIdentifier, w: Int, h: Int, image: CGImage)?
    func drawHeroBackdrop(in context: CGContext, rect: NSRect, scale: CGFloat = 1) -> Bool {
        guard showsHero, rect.width > 0, rect.height > 0 else { return false }
        let s = scale > 0 ? scale : 1
        let px = (rect.minX * s).rounded()
        let py = (rect.minY * s).rounded()
        let pw = max(1, Int((rect.width * s).rounded()))
        let ph = max(1, Int((rect.height * s).rounded()))
        let aligned = CGRect(x: px / s, y: py / s, width: CGFloat(pw) / s, height: CGFloat(ph) / s)
        let img = banner.currentCGImage
        let dissolving = banner.outgoingCGImage != nil
        if let img, !dissolving, let c = cachedHeroBackdrop,
           c.id == ObjectIdentifier(img), c.w == pw, c.h == ph {
            context.draw(c.image, in: aligned)
            return true
        }
        let renderInto: (CGContext, CGRect) -> Void = { ctx, r in
            ctx.saveGState()
            ctx.clip(to: r)
            let drawAspectFill = { (image: CGImage, alpha: CGFloat) in
                let iw = CGFloat(image.width), ih = CGFloat(image.height)
                guard iw > 0, ih > 0 else { return }
                let fit = max(r.width / iw, r.height / ih)
                let dw = iw * fit, dh = ih * fit
                let dst = CGRect(x: r.midX - dw / 2, y: r.midY - dh / 2, width: dw, height: dh)
                ctx.setAlpha(alpha)
                ctx.draw(image, in: dst)
            }
            if let img {
                drawAspectFill(img, 1)
            } else {
                ctx.setFillColor(Self.heroPlaceholderFill)
                ctx.fill(r)
            }
            if let (outImg, opacity) = self.banner.outgoingCGImage, opacity > 0.001 {
                drawAspectFill(outImg, CGFloat(opacity))
            }
            ctx.setAlpha(1)
            let edge = CGColor(gray: 0, alpha: 0.76)
            let clear = CGColor(gray: 0, alpha: 0)
            if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                                         colors: [edge, clear, clear, edge] as CFArray,
                                         locations: [0, 0.45, 0.64, 1]) {
                ctx.drawLinearGradient(gradient,
                                       start: CGPoint(x: r.midX, y: r.maxY),
                                       end: CGPoint(x: r.midX, y: r.minY),
                                       options: [])
            }
            ctx.restoreGState()
        }
        if let img, !dissolving, let space = context.colorSpace,
           let off = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: 0,
                               space: space, bitmapInfo: context.bitmapInfo.rawValue) {
            renderInto(off, CGRect(origin: .zero, size: CGSize(width: pw, height: ph)))
            if let cached = off.makeImage() {
                cachedHeroBackdrop = (ObjectIdentifier(img), pw, ph, cached)
                context.draw(cached, in: aligned)
                return true
            }
        }
        renderInto(context, aligned)
        return true
    }

    func drawSectionBarBackdrop(in context: CGContext, chrome: NSView, crop: NSRect) {
        guard !isHidden else { return }
        var labelColor = NSColor.labelColor
        var accentColor = NSColor.controlAccentColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            if let resolved = NSColor.labelColor.usingColorSpace(.sRGB) { labelColor = resolved }
            if let resolved = NSColor.controlAccentColor.usingColorSpace(.sRGB) { accentColor = resolved }
        }
        if !heading.isHidden, !heading.stringValue.isEmpty {
            let rect = chrome.convert(heading.frame, from: self)
            if rect.intersects(crop) {
                let baselineY = crop.height - rect.maxY + 6
                PosterBackdropCache.drawTruncatedLine(heading.stringValue, font: Self.headingFont,
                                                      color: labelColor, x: rect.minX + 2,
                                                      baselineY: baselineY, maxWidth: rect.width, in: context)
            }
        }
        if !showAll.isHidden, !showAll.title.isEmpty {
            let rect = chrome.convert(showAll.frame, from: self)
            if rect.intersects(crop) {
                let baselineY = crop.height - rect.maxY + 8
                PosterBackdropCache.drawTruncatedLine(showAll.title, font: Self.showAllFont,
                                                      color: accentColor, x: rect.minX + 8,
                                                      baselineY: baselineY, maxWidth: rect.width - 14, in: context)
            }
        }
    }

    // Keep the current artwork and controls together until the next image is ready.
    private func present(_ id: Int, fallback: (@MainActor () -> NSImage?)?, caption: @escaping () -> Void) {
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
                self.commitHero(image, id: id)
            } else {
                let fb = fallback?()?.cgImage(forProposedRect: nil, context: nil, hints: nil)
                self.commitHero(fb, id: id)
            }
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
        banner.replaceHero(image, transition: window == nil ? nil : transition)
        NotificationCenter.default.post(name: GlassChromeView.artChanged, object: self)
        presentedID = id
        pendingCaption?()
        pendingCaption = nil
        needsLayout = true
        CATransaction.commit()
    }

    func updateStore(id: Int, name: String, bannerCount: Int, all: Bool, searching: Bool) {
        storeMode = true
        let hide = all || searching
        [banner, title, details].forEach { $0.isHidden = hide }
        heading.stringValue = searching ? "Search Results" : all ? "All Games" : "Featured Games"
        showAll.title = all ? "Featured" : "Show All"
        showAll.isHidden = searching || !hasCatalog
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
        [banner, title, details].forEach { $0.isHidden = hide }
        arrows.forEach { $0.isHidden = hide || count < 2 }
        heading.stringValue = searching ? "Search Results" : all ? "All Games" : "Recently Added"
        showAll.title = all ? "Featured" : "Show All"
        showAll.isHidden = searching || !hasCatalog
        if let game, !hide {
            let id = game.appID
            present(id, fallback: { [weak list] in list?.image(for: id) }) { [weak self, weak list] in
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

    private var lastReportedHeroHeight: CGFloat = -1
    override func layout() {
        super.layout()
        if lastReportedHeroHeight != heroHeight {
            lastReportedHeroHeight = heroHeight
            NotificationCenter.default.post(name: GlassChromeView.artChanged, object: self)
        }
        let left = leading + 28, right = bounds.width - 28
        let h = heroHeight, w = max(1, right - left - 110)
        let showShortcuts = !storeMode && w >= 400 && !banner.isHidden
        for (i, b) in shortcuts.enumerated() {
            b.isHidden = !showShortcuts || (i < 2 && (appID == 480 || !(1...0xffffff).contains(appID ?? 0)))
            b.frame = NSRect(x: right - 236 + CGFloat(i) * 44, y: h - 61, width: 40, height: 38)
        }
        banner.frame = NSRect(x: 0, y: 0, width: max(1, bounds.width), height: h)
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
        showAll.frame = NSRect(x: right - 84, y: bounds.height - 43, width: 88, height: 25)
        let edge = showAll.isHidden ? right : showAll.frame.minX - 10
        let size = selectGames.intrinsicContentSize
        selectGames.frame = NSRect(x: edge - size.width, y: bounds.height - 46, width: size.width, height: size.height)
        let headingEnd = selectGames.isHidden ? edge : selectGames.frame.minX - 12
        heading.frame = NSRect(x: left - 2, y: bounds.height - 44, width: max(1, headingEnd - left), height: 27)
    }

    @objc private func step(_ sender: NSButton) { onStep?(sender.tag) }
    @objc private func toggleAll() { onAll?() }
    @objc private func beginSelection() { onSelectGames?() }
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

private final class LibraryGrid: PosterCollectionView {
    weak var library: LibraryGallery?

    override func selectAll(_ sender: Any?) { library?.selectAll(sender) }

    override func keyDown(with event: NSEvent) {
        if library?.isSelecting == true {
            if deleteKeyCodes.contains(event.keyCode) {
                if !event.isARepeat { removeApps(nil) }
                return
            }
            if event.keyCode == 53 { cancelOperation(nil); return }
        }
        super.keyDown(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        if library?.isSelecting == true { library?.endSelection() }
        else { super.cancelOperation(sender) }
    }

    // Match the list's File > Remove responder-chain action.
    @objc func removeApps(_ sender: Any?) { library?.removeSelection() }

    @objc func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(removeApps(_:)) {
            return library?.isSelecting == true && !selectionIndexPaths.isEmpty
        }
        return true
    }
}

final class LibraryGallery: NSView, NSCollectionViewDataSource, NSCollectionViewDelegate {
    private let grid = LibraryGrid(frame: .zero)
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
    private(set) var isSelecting = false
    private var rangeAnchor: Int?
    private let selectionBar = NSStackView()
    private let divider = NSBox()
    private let countLabel = NSTextField(labelWithString: "")
    private lazy var allButton = makeButton(title: "Select All", target: self, action: #selector(toggleSelection))
    private lazy var removeButton = makeButton(title: "Remove…", target: self, action: #selector(removeSelection))
    private lazy var cancelButton = makeButton(title: "Cancel", target: self, action: #selector(endSelection))
    var onArtwork: ((Bool) -> Void)?
    var hasArtwork: Bool { !all && query.isEmpty && !games.isEmpty }
    var leadingInset: CGFloat = 0 { didSet { if oldValue != leadingInset { needsLayout = true } } }
    var topInset: CGFloat = 0 { didSet { if oldValue != topInset { needsLayout = true } } }

    init(list: AppCardListView) {
        self.list = list
        super.init(frame: .zero)
        grid.library = self
        grid.collectionViewLayout = flow
        grid.backgroundColors = [.textBackgroundColor]
        grid.isSelectable = true
        grid.allowsEmptySelection = true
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
        setupSelectionBar()
        header.onSelectGames = { [weak self] in self?.beginSelection() }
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

    // Use collection selection for drawing and keyboard navigation. Convert to IDs
    // before changing the data source, so filtering can never retarget a removal.
    var selectedGameIDs: Set<Int> {
        guard isSelecting else { return [] }
        return Set(grid.selectionIndexPaths.compactMap { path in
            games.indices.contains(path.item) ? games[path.item].appID : nil
        })
    }

    private func setupSelectionBar() {
        countLabel.font = .systemFont(ofSize: 13, weight: .medium)
        countLabel.lineBreakMode = .byTruncatingTail
        removeButton.contentTintColor = .systemRed
        removeButton.toolTip = "Remove selected games from the library"
        selectionBar.orientation = .horizontal
        selectionBar.alignment = .centerY
        selectionBar.spacing = 10
        let space = NSView()
        space.setContentHuggingPriority(.defaultLow, for: .horizontal)
        [countLabel, space, allButton, cancelButton, removeButton].forEach { selectionBar.addArrangedSubview($0) }
        // A hidden stack still resolves its minimum spacing before the first layout.
        selectionBar.setFrameSize(selectionBar.fittingSize)
        divider.boxType = .separator
        divider.isHidden = true
        selectionBar.isHidden = true
        addSubview(divider)
        addSubview(selectionBar)
    }

    private func updateSelectionBar() {
        guard isSelecting else { return }
        let count = grid.selectionIndexPaths.count
        countLabel.stringValue = "\(count) selected"
        removeButton.isEnabled = count > 0
        allButton.title = count == games.count ? "Deselect All" : "Select All"
    }

    private func setSelectionMode(_ active: Bool) {
        guard isSelecting != active else { return }
        grid.clearHover()
        isSelecting = active
        rangeAnchor = nil
        grid.selectionIndexPaths = []
        grid.allowsMultipleSelection = active
        for case let item as PosterItem in grid.visibleItems() { item.selecting = active }
        header.selecting = active
        selectionBar.isHidden = !active
        divider.isHidden = !active
        updateSelectionBar()
        needsLayout = true
    }

    func beginSelection() {
        guard !games.isEmpty else { return }
        setSelectionMode(true)
        window?.makeFirstResponder(grid)
    }

    @objc func endSelection() {
        setSelectionMode(false)
        window?.makeFirstResponder(grid)
    }

    override func selectAll(_ sender: Any?) {
        guard !games.isEmpty else { return }
        beginSelection()
        grid.selectionIndexPaths = Set(games.indices.map { IndexPath(item: $0, section: 0) })
        updateSelectionBar()
    }

    @objc private func toggleSelection() {
        if grid.selectionIndexPaths.count == games.count {
            grid.selectionIndexPaths = []
            rangeAnchor = nil
            updateSelectionBar()
            window?.makeFirstResponder(grid)
        } else { selectAll(nil) }
    }

    @objc func removeSelection() {
        let ids = selectedGameIDs
        guard !ids.isEmpty else { return }
        if list.remove(ids: Array(ids)) { endSelection() }
        else { window?.makeFirstResponder(grid) }
    }

    // Ordinary clicks keep the per-game menu. Once in selection mode, a plain
    // click toggles a tile. Shift replaces the range and Command-Shift adds to it.
    @discardableResult
    func clickGame(_ id: Int, modifiers: NSEvent.ModifierFlags) -> Bool {
        guard isSelecting || !modifiers.isDisjoint(with: [.command, .shift]) else {
            select(id)
            return false
        }
        guard let index = games.firstIndex(where: { $0.appID == id }) else { return true }
        beginSelection()
        var paths = grid.selectionIndexPaths
        if modifiers.contains(.shift) {
            let start = games.firstIndex { $0.appID == (rangeAnchor ?? currentID) } ?? index
            rangeAnchor = games[start].appID
            if !modifiers.contains(.command) { paths.removeAll() }
            for i in min(start, index)...max(start, index) {
                paths.insert(IndexPath(item: i, section: 0))
            }
        } else {
            let path = IndexPath(item: index, section: 0)
            if !paths.insert(path).inserted { paths.remove(path) }
            rangeAnchor = id
        }
        grid.selectionIndexPaths = paths
        updateSelectionBar()
        return true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { setSelectionMode(false) }
    }

    func reload(search: String? = nil) {
        let selected = selectedGameIDs
        if let search { query = search.trimmingCharacters(in: .whitespacesAndNewlines) }
        games = Array(list.filteredGames.reversed())
        if !games.contains(where: { $0.appID == currentID }) { currentID = games.first?.appID }
        empty.stringValue = query.isEmpty ? "Import a game to get started." : "No matching games"
        empty.isHidden = !games.isEmpty
        header.isHidden = games.isEmpty
        grid.reloadData()
        if games.isEmpty {
            setSelectionMode(false)
        } else if isSelecting {
            if !games.contains(where: { $0.appID == rangeAnchor }) { rangeAnchor = nil }
            grid.selectionIndexPaths = Set(games.indices.compactMap { i in
                selected.contains(games[i].appID) ? IndexPath(item: i, section: 0) : nil
            })
            updateSelectionBar()
        }
        updateHeader()
        if search != nil { scroll.contentView.scroll(to: .zero) }
    }

    func animateLeadingInset(to targetWidth: CGFloat) {
        let w = scroll.contentSize.width
        guard w > 0 else { leadingInset = targetWidth; return }
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            leadingInset = targetWidth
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
            grid.animator().performBatchUpdates(nil)
        }
    }

    func updateAnimatingLeading(_ width: CGFloat) {
        header.updateLeadingOnly(width)
    }

    func drawToolbarBackdrop(in context: CGContext, chrome: NSView, crop: NSRect, scale: CGFloat) -> Bool {
        guard window === chrome.window, !isHiddenOrHasHiddenAncestor else { return false }
        guard !games.isEmpty else { return true }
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
        for case let item as PosterItem in grid.visibleItems() {
            let rect = chrome.convert(item.view.bounds, from: item.view)
            guard rect.intersects(crop) else { continue }
            let dest = NSRect(x: rect.minX, y: crop.height - rect.maxY, width: rect.width, height: rect.height)
            _ = item.sample(in: context, at: dest, scale: scale)
        }
        return true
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
        if !isSelecting { grid.selectionIndexPaths = [IndexPath(item: i, section: 0)] }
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
        let bottom: CGFloat = isSelecting ? 60 : 0
        let left = leadingInset
        scroll.frame = NSRect(x: 0, y: bottom, width: bounds.width, height: max(0, bounds.height - bottom))
        if isSelecting {
            let width = max(1, bounds.width - left - 56)
            selectionBar.frame = NSRect(x: left + 28, y: 14, width: width, height: 32)
            divider.frame = NSRect(x: left + 28, y: bottom - 1, width: width, height: 1)
        }
        let w = scroll.contentSize.width
        header.arrange(flow: flow, width: w, left: left, topInset: 52, artwork: hasArtwork)
        empty.frame = NSRect(x: left, y: bounds.midY - 15, width: w - left, height: 30)
    }

    func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
        games.count
    }
    func collectionView(_ collectionView: NSCollectionView, itemForRepresentedObjectAt indexPath: IndexPath) -> NSCollectionViewItem {
        let item = collectionView.makeItem(withIdentifier: reuse, for: indexPath) as! PosterItem
        item.onClick = { [weak self] in self?.clickGame($0, modifiers: $1) ?? true }
        item.selecting = isSelecting
        item.configure(games[indexPath.item], list: list)
        return item
    }
    func collectionView(_ collectionView: NSCollectionView, didDeselectItemsAt indexPaths: Set<IndexPath>) {
        updateSelectionBar()
    }

    func collectionView(_ collectionView: NSCollectionView, didSelectItemsAt indexPaths: Set<IndexPath>) {
        if isSelecting { updateSelectionBar(); return }
        guard let i = indexPaths.first?.item, games.indices.contains(i) else { return }
        lastBannerID = games[i].appID
        currentID = games[i].appID
        updateHeader()
    }
}
