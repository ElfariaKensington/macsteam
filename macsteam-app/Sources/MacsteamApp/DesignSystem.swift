// Shared type scale, spacing, colors, and reusable views.

import AppKit

enum Typography {
    static var largeTitle: NSFont { .preferredFont(forTextStyle: .largeTitle) }
    static var sectionHeader: NSFont {
        .preferredFont(forTextStyle: .headline)
    }
    static var body: NSFont { .preferredFont(forTextStyle: .body) }
    static var caption: NSFont { .preferredFont(forTextStyle: .subheadline) }
    static var columnHeader: NSFont {
        let size = NSFont.preferredFont(forTextStyle: .subheadline).pointSize
        return .systemFont(ofSize: size, weight: .semibold)
    }
}

enum Colors {
    static var cardFill: NSColor {
        NSColor(name: "cardFill") { appearance in
            let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            return dark ? NSColor(white: 1, alpha: 0.055) : NSColor(white: 0, alpha: 0.027)
        }
    }
    static var hairline: NSColor { .labelColor.withAlphaComponent(0.105) }
    static var secondaryText: NSColor { .secondaryLabelColor }
    static var quiet: NSColor { .tertiaryLabelColor }
}

enum Metrics {
    static let paneMargin: CGFloat = 24
    static let headerGap: CGFloat = 18
    static let cornerRadius: CGFloat = 10
    static let hairlineAlpha: CGFloat = 0.6
    static let formColumnWidth: CGFloat = 460
}

extension NSView {
    func applyCardSurface() {
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 0.5
        applyCardSurfaceColors()
    }

    func applyCardSurfaceColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance { [weak self] in
            self?.layer?.backgroundColor = Colors.cardFill.cgColor
            self?.layer?.borderColor = Colors.hairline.cgColor
        }
    }
}

// MARK: - Grouped settings cards

final class SettingRow: NSView {
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    let control: NSView

    init(title: String, subtitle: String? = nil, control: NSView) {
        self.control = control
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = .systemFont(ofSize: 13.5)
        titleLabel.textColor = .labelColor
        titleLabel.stringValue = title
        titleLabel.lineBreakMode = .byWordWrapping
        titleLabel.maximumNumberOfLines = 0
        titleLabel.translatesAutoresizingMaskIntoConstraints = false
        titleLabel.setContentHuggingPriority(.defaultLow, for: .horizontal)

        subtitleLabel.font = .systemFont(ofSize: 12)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.stringValue = subtitle ?? ""
        subtitleLabel.lineBreakMode = .byWordWrapping
        subtitleLabel.maximumNumberOfLines = 0
        subtitleLabel.isHidden = (subtitle == nil)
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false

        for field in [titleLabel, subtitleLabel] {
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            field.setContentCompressionResistancePriority(.required, for: .vertical)
        }
        control.translatesAutoresizingMaskIntoConstraints = false
        control.setContentHuggingPriority(.required, for: .horizontal)
        control.setContentCompressionResistancePriority(.required, for: .horizontal)
        if control.accessibilityLabel()?.isEmpty ?? true {
            control.setAccessibilityLabel(title)
        }
        if let subtitle { control.setAccessibilityHelp(subtitle) }

        let textStack = NSStackView(views: subtitle == nil ? [titleLabel] : [titleLabel, subtitleLabel])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2
        textStack.translatesAutoresizingMaskIntoConstraints = false

        addSubview(textStack)
        addSubview(control)

        NSLayoutConstraint.activate([
            textStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: SettingsCard.hInset),
            textStack.topAnchor.constraint(equalTo: topAnchor, constant: SettingsCard.vInset),
            textStack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -SettingsCard.vInset),

            control.centerYAnchor.constraint(equalTo: textStack.centerYAnchor),
            control.leadingAnchor.constraint(greaterThanOrEqualTo: textStack.trailingAnchor, constant: 16),
            control.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -SettingsCard.hInset),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    func setText(title: String, subtitle: String) {
        titleLabel.stringValue = title
        subtitleLabel.stringValue = subtitle
        subtitleLabel.isHidden = subtitle.isEmpty
        control.setAccessibilityLabel(title)
        control.setAccessibilityHelp(subtitle)
    }
}

final class SettingsCard: NSView {
    static let hInset: CGFloat = 18
    static let vInset: CGFloat = 14

    init(rows: [SettingRow]) {
        super.init(frame: .zero)
        translatesAutoresizingMaskIntoConstraints = false
        applyCardSurface()

        var previous: NSView?
        for (index, row) in rows.enumerated() {
            addSubview(row)
            NSLayoutConstraint.activate([
                row.leadingAnchor.constraint(equalTo: leadingAnchor),
                row.trailingAnchor.constraint(equalTo: trailingAnchor),
            ])
            if let previous {
                let sep = NSBox()
                sep.boxType = .separator
                sep.translatesAutoresizingMaskIntoConstraints = false
                addSubview(sep)
                NSLayoutConstraint.activate([
                    sep.heightAnchor.constraint(equalToConstant: 1),
                    sep.topAnchor.constraint(equalTo: previous.bottomAnchor),
                    sep.leadingAnchor.constraint(equalTo: leadingAnchor, constant: Self.hInset),
                    sep.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -Self.hInset),
                    row.topAnchor.constraint(equalTo: sep.bottomAnchor),
                ])
            } else {
                row.topAnchor.constraint(equalTo: topAnchor).isActive = true
            }
            if index == rows.count - 1 {
                row.bottomAnchor.constraint(equalTo: bottomAnchor).isActive = true
            }
            previous = row
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyCardSurfaceColors()
    }

}

@MainActor
func settingsGroupLabel(_ text: String) -> NSTextField {
    let l = NSTextField(labelWithString: text)
    l.font = .systemFont(ofSize: 14, weight: .semibold)
    l.textColor = .labelColor
    l.translatesAutoresizingMaskIntoConstraints = false
    return l
}

@MainActor
func presentAlert(_ title: String, _ message: String, style: NSAlert.Style = .informational) {
    let a = NSAlert()
    a.messageText = title
    a.informativeText = message
    a.alertStyle = style
    a.runModal()
}

@MainActor
func presentAppManagementAlert() {
    let a = NSAlert()
    a.messageText = "macSteam needs permission to modify apps"
    a.informativeText = "Enable macSteam under Privacy & Security \u{203A} App Management, "
        + "then try again."
    a.alertStyle = .warning
    a.addButton(withTitle: "Open Settings")
    a.addButton(withTitle: "Cancel")
    guard a.runModal() == .alertFirstButtonReturn else { return }
    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AppBundles") {
        NSWorkspace.shared.open(url)
    }
}

/// Which macOS privacy pane unblocks writing into a game folder.
enum FileAccessGuidance {
    enum Pane: String {
        case filesAndFolders = "Privacy_FilesAndFolders"
        case fullDiskAccess = "Privacy_AllFiles"
        case appBundles = "Privacy_AppBundles"

        var title: String {
            switch self {
            case .filesAndFolders: return "Files & Folders"
            case .fullDiskAccess: return "Full Disk Access"
            case .appBundles: return "App Management"
            }
        }
        var url: URL {
            URL(string: "x-apple.systempreferences:com.apple.preference.security?\(rawValue)")!
        }
    }

    static func pane(forPath path: String, home: String = NSHomeDirectory()) -> Pane {
        if path.contains(".app/") || path.hasSuffix(".app") { return .appBundles }
        if path.hasPrefix("/Volumes/") { return .filesAndFolders }
        for folder in ["Desktop", "Documents", "Downloads"] where path.hasPrefix("\(home)/\(folder)") {
            return .filesAndFolders
        }
        return .fullDiskAccess
    }

    static func explanation(forPath path: String) -> String {
        let pane = pane(forPath: path)
        return "macOS is blocking macSteam from changing files in:\n\(path)\n\n"
            + "Allow macSteam under Privacy & Security \u{203A} \(pane.title), then try again."
            + (pane == .fullDiskAccess ? "" : " If the game folder is somewhere else, Full Disk Access also works.")
    }
}

@MainActor
func presentFileAccessAlert(path: String) {
    let pane = FileAccessGuidance.pane(forPath: path)
    let a = NSAlert()
    a.messageText = "macSteam needs permission to change this game"
    a.informativeText = FileAccessGuidance.explanation(forPath: path)
    a.alertStyle = .warning
    a.addButton(withTitle: "Open \(pane.title)")
    if pane != .fullDiskAccess { a.addButton(withTitle: "Open Full Disk Access") }
    a.addButton(withTitle: "Cancel")
    switch a.runModal() {
    case .alertFirstButtonReturn: NSWorkspace.shared.open(pane.url)
    case .alertSecondButtonReturn where pane != .fullDiskAccess: NSWorkspace.shared.open(FileAccessGuidance.Pane.fullDiskAccess.url)
    default: break
    }
}

@MainActor
func makeScrollView(horizontalScroller: Bool = false) -> ElasticScrollView {
    let scroll = ElasticScrollView()
    scroll.drawsBackground = false
    scroll.hasVerticalScroller = true
    scroll.hasHorizontalScroller = horizontalScroller
    scroll.autohidesScrollers = true
    scroll.borderType = .noBorder
    return scroll
}

extension NSButton {
    func applyCapsuleStyle() {
        bezelStyle = .rounded
        if #available(macOS 26, *) {
            borderShape = .capsule
        }
    }
}

@MainActor
func makeButton(title: String, target: Any?, action: Selector) -> NSButton {
    let b = GlassButton(title: title, target: target, action: action)
    b.translatesAutoresizingMaskIntoConstraints = false
    b.applyCapsuleStyle()
    b.controlSize = .regular
    return b
}

enum StatusTone {
    case ok
    case warn
    case bad
    case neutral

    var color: NSColor {
        switch self {
        case .ok: return .systemGreen
        case .warn: return .systemOrange
        case .bad: return .systemRed
        case .neutral: return .tertiaryLabelColor
        }
    }
    var symbol: String {
        switch self {
        case .ok: return "checkmark.circle.fill"
        case .warn, .bad: return "exclamationmark.triangle.fill"
        case .neutral: return "minus"
        }
    }
}

@MainActor
func runBusy(spinner: NSProgressIndicator,
             setBusy: @escaping @MainActor (Bool) -> Void,
             refresh: @escaping @MainActor () -> Void,
             work: @escaping @Sendable () throws -> Void) {
    setBusy(true)
    spinner.startAnimation(nil)
    DispatchQueue.global(qos: .userInitiated).async {
        let result: Result<Void, Error> = Result { try work() }
        DispatchQueue.main.async {
            spinner.stopAnimation(nil)
            setBusy(false)
            if case .failure(let error) = result {
                if error is SteamInstaller.PermissionDenied {
                    presentAppManagementAlert()
                } else {
                    presentAlert("Couldn't complete", error.localizedDescription, style: .warning)
                }
            }
            refresh()
        }
    }
}

let deleteKeyCodes: Set<UInt16> = [51, 117]

// MARK: - Empty state

final class EmptyStateView: NSStackView {
    init(symbol: String, prompt: String, hint: String) {
        super.init(frame: .zero)

        let glyph = NSImageView()
        glyph.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        glyph.symbolConfiguration = .init(pointSize: 34, weight: .regular)
        glyph.contentTintColor = Colors.quiet
        glyph.setAccessibilityElement(false)

        let promptLabel = NSTextField(labelWithString: prompt)
        promptLabel.font = Typography.body
        promptLabel.textColor = Colors.secondaryText
        promptLabel.alignment = .center

        let hintLabel = NSTextField(labelWithString: hint)
        hintLabel.font = Typography.caption
        hintLabel.textColor = Colors.quiet
        hintLabel.alignment = .center

        orientation = .vertical
        alignment = .centerX
        spacing = 4
        setViews([glyph, promptLabel, hintLabel], in: .center)
        setCustomSpacing(8, after: glyph)
        translatesAutoresizingMaskIntoConstraints = false
    }
    required init?(coder: NSCoder) { fatalError() }
}

final class ResettableSlider: NSSlider {
    private let glass = GlassSurface(frame: .zero)
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        focusRingType = .none
        NotificationCenter.default.removeObserver(self,name:NSWindow.didResignKeyNotification,object:nil)
        if let window {
            NotificationCenter.default.addObserver(self,selector:#selector(cancelSlider),name:NSWindow.didResignKeyNotification,object:window)
        }
        glass.kind = 3
        glass.fitControl(self)
        if glass.superview == nil { addSubview(glass) }
        needsDisplay = true
    }
    override func layout() { super.layout(); glass.fitControl(self) }
    override func draw(_ dirtyRect: NSRect) {
        glass.enabled = isEnabled
        glass.value = CGFloat((doubleValue-minValue)/max(0.001,maxValue-minValue))
        glass.paint()
    }
    override var intrinsicContentSize: NSSize { NSSize(width: super.intrinsicContentSize.width, height: 32) }
    var defaultValue: Double?

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.option), let value = defaultValue {
            doubleValue = value
            sendAction(action, to: target)
            return
        }
        window?.makeFirstResponder(self)
        trackGlass(event,1)
    }
    @objc private func cancelSlider() { cancelOperation(nil) }
    private func trackGlass(_ event: NSEvent?, _ type: Int32) {
        guard isEnabled else { return }
        let value = glass.input(event,type)
        if value >= 0 {
            doubleValue = minValue + Double(value)*(maxValue-minValue)
            sendAction(action,to:target)
        }
    }
    override func mouseDragged(with event: NSEvent) { trackGlass(event,0) }
    override func mouseUp(with event: NSEvent) { trackGlass(event,2) }
    override func cancelOperation(_ sender: Any?) { trackGlass(nil,3) }

    func snappedValue(min minVal: CGFloat, max maxVal: CGFloat, snapDistance: CGFloat) -> CGFloat {
        var h = Swift.min(Swift.max(CGFloat(doubleValue).rounded(), minVal), maxVal)
        if let def = defaultValue, abs(h - CGFloat(def)) <= snapDistance {
            h = CGFloat(def)
            doubleValue = Double(h)
        }
        return h
    }
}

@MainActor
func makeSizeSliderBar(
    slider: ResettableSlider,
    min minVal: CGFloat,
    max maxVal: CGFloat,
    defaultValue: CGFloat,
    currentValue: CGFloat,
    accessibilityLabel: String,
    smallGlyphSize: CGFloat = 11,
    largeGlyphSize: CGFloat = 17
) -> NSStackView {
    slider.minValue = Double(minVal)
    slider.maxValue = Double(maxVal)
    slider.doubleValue = Double(currentValue)
    slider.defaultValue = Double(defaultValue)
    slider.controlSize = .regular
    slider.isContinuous = true
    slider.setContentHuggingPriority(.defaultLow, for: .horizontal)
    slider.setAccessibilityLabel(accessibilityLabel)
    slider.widthAnchor.constraint(equalToConstant: 140).isActive = true
    slider.numberOfTickMarks = 9
    slider.allowsTickMarkValuesOnly = false

    let small = NSImageView()
    small.image = NSImage(systemSymbolName: "photo", accessibilityDescription: nil)
    small.symbolConfiguration = .init(pointSize: smallGlyphSize, weight: .regular)
    small.contentTintColor = Colors.secondaryText
    small.setAccessibilityElement(false)

    let large = NSImageView()
    large.image = NSImage(systemSymbolName: "photo", accessibilityDescription: nil)
    large.symbolConfiguration = .init(pointSize: largeGlyphSize, weight: .regular)
    large.contentTintColor = Colors.secondaryText
    large.setAccessibilityElement(false)

    let bar = NSStackView(views: [small, slider, large])
    bar.orientation = .horizontal
    bar.alignment = .centerY
    bar.spacing = 5
    bar.translatesAutoresizingMaskIntoConstraints = false
    return bar
}

// The host supplies native keyboard, editing, accessibility and target/action.
// These controls render their surfaces using the same Metal package as the window.
import GlassChrome

@MainActor
final class GlassSurface: NSView {
    private final class Resource {
        let pointer: OpaquePointer?
        init(_ metal: CAMetalLayer) { pointer = msCreate(Unmanaged.passUnretained(metal).toOpaque()) }
        deinit { msDestroy(pointer) }
    }
    private let metal = CAMetalLayer()
    private var resource: Resource?
    private var pendingChoices: [String] = []
    private func activePointer() -> OpaquePointer? {
        if let resource { return resource.pointer }
        let created = Resource(metal)
        resource = created
        if !pendingChoices.isEmpty {
            for (i, title) in pendingChoices.enumerated() {
                msChoice(created.pointer, Int32(i + 1), title)
            }
        }
        return created.pointer
    }
    func releaseResources() {
        resource = nil
        last = nil
        texture = nil
        forceTick = false
        if metal.drawableSize != .zero { metal.drawableSize = .zero }
    }
    // Preserve the hit rectangle while allowing spring stretch and shadow
    // outside it. Do not resize a Metal drawable in the middle of a drag.
    func fitControl(_ control:NSView) {
        control.clipsToBounds = false
        control.layer?.masksToBounds = false
        let b = control.bounds
        let margin:CGFloat = 16
        let frame = b.insetBy(dx:-margin,dy:-margin)
        if self.frame != frame { self.frame = frame }
        let h = kind == 6 ? min(b.height,24) : b.height
        anchor = NSRect(x:margin+1,y:margin+(b.height-h)/2+1,width:max(0,b.width-2),height:max(0,h-2))
        if kind == 6 { anchor = anchor.insetBy(dx:0,dy:-1) }
    }
    static func sample(_ view:NSView, rect:NSRect, scale:CGFloat) -> CGImage? {
        guard let layer = view.layer, rect.width > 0, rect.height > 0,
              let context = CGContext(data:nil,width:Int(ceil(rect.width*scale)),height:Int(ceil(rect.height*scale)),
                                      bitsPerComponent:8,bytesPerRow:0,space:CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.scaleBy(x:scale,y:scale)
        var fillColor = NSColor.textBackgroundColor.cgColor
        view.effectiveAppearance.performAsCurrentDrawingAppearance {
            fillColor = NSColor.textBackgroundColor.cgColor
        }
        context.setFillColor(fillColor)
        context.fill(NSRect(origin:.zero,size:rect.size))
        context.translateBy(x:-rect.minX,y:-rect.minY)
        layer.render(in:context)
        return context.makeImage()
    }
    var texture: CGImage? { didSet { last = nil } }
    var kind: Int32 = 0
    var label = ""
    var enabled = true
    var primary = false
    var destructive = false
    var anchor = NSRect.zero
    var value: CGFloat = 0
    private var nextFrame = false
    private var forceTick = false
    private var lastTime = CACurrentMediaTime()
    var menuLabels: [String] {
        guard let ptr = activePointer() else { return [] }
        var labels = [String]()
        while let title = msMenuLabel(ptr, Int32(labels.count+1)) {
            labels.append(String(cString:title))
        }
        return labels
    }
    var frozen = false
    var menuOpen: Bool {
        guard let ptr = resource?.pointer else { return false }
        return msMenuOpen(ptr) != 0
    }
    func choices(_ titles: [String]) {
        pendingChoices = titles
        if let ptr = resource?.pointer {
            for (i,title) in titles.enumerated() { msChoice(ptr,Int32(i+1),title) }
        }
    }
    @discardableResult func input(_ event: NSEvent?, _ type: Int32) -> Float {
        if let event, type != 4 { cursor = convert(event.locationInWindow,from:nil) }
        let trackingMenu = kind == 6 && primary && menuOpen
        let ptr = activePointer()
        let result = msControlEvent(ptr,kind,type,Float(cursor.x),Float(bounds.height-cursor.y),
                                    type == 4 ? Int32(event?.keyCode ?? 36) : 0)
        if result >= 0 && [2,3,4,6].contains(kind) { value = CGFloat(result) }
        if trackingMenu && !menuOpen { frozen = true; return result }
        forceTick = true
        last = nil
        paint()
        return result
    }
    var cursor = NSPoint(x: -1, y: -1)
    private var last: (MSWidget, String)?
    override init(frame: NSRect) {
        super.init(frame: frame)
        metal.isOpaque = false
        wantsLayer = true
        layer = metal
        autoresizingMask = [.width,.height]
        setAccessibilityElement(false)
    }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSColor.systemColorsDidChangeNotification, object: nil)
        if window == nil {
            releaseResources()
            return
        }
        NotificationCenter.default.addObserver(self, selector: #selector(systemColorsChanged),
                                               name: NSColor.systemColorsDidChangeNotification, object: nil)
        last = nil
        paint()
    }
    @objc private func systemColorsChanged() {
        last = nil
        paint()
    }
    override func layout() { super.layout(); paint() }
    override func viewDidChangeEffectiveAppearance() { super.viewDidChangeEffectiveAppearance(); paint() }
    override func viewDidChangeBackingProperties() { super.viewDidChangeBackingProperties(); paint() }
    func paint() {
        guard !frozen, let window, !isHiddenOrHasHiddenAncestor, bounds.width > 1, bounds.height > 1 else { return }
        var accent = NSColor.systemBlue
        effectiveAppearance.performAsCurrentDrawingAppearance {
            accent = NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? .systemBlue
        }
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua,.aqua]) == .darkAqua
        var state = MSWidget()
        state.w = Float(bounds.width)
        state.h = Float(bounds.height)
        state.scale = Float(window.backingScaleFactor)
        state.x = Float(cursor.x)
        state.y = Float(bounds.height - cursor.y)
        state.red = Float(accent.redComponent)
        state.green = Float(accent.greenComponent)
        state.blue = Float(accent.blueComponent)
        state.kind = kind
        state.progress = Float(value)
        state.ax = Float(anchor.minX)
        state.ay = Float(bounds.height-anchor.maxY)
        state.aw = Float(anchor.width)
        state.ah = Float(anchor.height)
        state.reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 1 : 0
        state.dark = dark ? 1 : 0
        state.enabled = enabled ? 1 : 0
        state.primary = primary ? 1 : 0
        state.destructive = destructive ? 1 : 0
        let now = CACurrentMediaTime()
        let moving = resource.map { msWidgetMoving($0.pointer, kind) != 0 } ?? false
        let changed = forceTick || (last.map { saved in
            var old = saved.0
            return saved.1 != label || memcmp(&old, &state, MemoryLayout<MSWidget>.size) != 0
        } ?? true)
        forceTick = false
        if !changed && !moving { return }
        metal.contentsScale = window.backingScaleFactor
        last = (state,label)
        state.dt = Float(min(1.0/30, max(0, now-lastTime)))
        lastTime = now
        let ptr = activePointer()
        msWidget(ptr, state, label, texture)
        if !nextFrame && msWidgetMoving(ptr, kind) != 0 {
            nextFrame = true
            DispatchQueue.main.asyncAfter(deadline:.now()+(1.0/60.0)) { [weak self] in
                self?.nextFrame = false
                self?.paint()
            }
        }
    }
}

class GlassButton: NSButton {
    let surface = GlassSurface(frame: .zero)
    var symbolName: String? { didSet { refreshSkin() } }
    var glassKind: Int32 = 0 { didSet { refreshSkin() } }
    private var area: NSTrackingArea?
    private var initializedSkin = false
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }
    override var acceptsFirstResponder: Bool { isEnabled }
    override var mouseDownCanMoveWindow: Bool { false }
    override var intrinsicContentSize: NSSize {
        if glassKind == 2 { return NSSize(width: 68, height: 34) }
        if glassKind == 4 { return NSSize(width: super.intrinsicContentSize.width+3, height: 20) }
        if glassKind == 6 { return NSSize(width: 116, height: 29) }
        if image != nil && (title.isEmpty || imagePosition == .imageOnly) { return NSSize(width: 29, height: 29) }
        return NSSize(width: max(58, ceil((title as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 13, weight: .regular)]).width)+27), height: 29)
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self,name:NSWindow.didResignKeyNotification,object:nil)
        guard let window else { cancelOperation(nil); return }
        NotificationCenter.default.addObserver(self,selector:#selector(lostKey),name:NSWindow.didResignKeyNotification,object:window)
        isBordered = false
        if surface.superview == nil {
            surface.kind = glassKind
            surface.fitControl(self)
            addSubview(surface)
        }
        focusRingType = .none
        initializedSkin = true
        if glassKind != 6 { surface.value = state == .on ? 1 : 0 }
        refreshSkin()
    }
    override func draw(_ dirtyRect: NSRect) { refreshSkin() }
    override func layout() { super.layout(); if surface.superview === self { surface.fitControl(self) }; refreshSkin() }
    override var title: String { didSet { invalidateIntrinsicContentSize(); refreshSkin() } }
    override var state: NSControl.StateValue { didSet { refreshSkin() } }
    override var isEnabled: Bool { didSet { refreshSkin() } }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard area == nil else { return }
        let tracking = NSTrackingArea(rect: .zero, options: [.inVisibleRect,.activeInKeyWindow,.mouseEnteredAndExited], owner: self)
        addTrackingArea(tracking)
        area = tracking
    }
    @objc private func lostKey() { cancelOperation(nil) }
    override func mouseEntered(with event: NSEvent) { surface.input(event,0) }
    override func mouseExited(with event: NSEvent) { surface.input(event,5) }
    override func mouseDown(with event: NSEvent) {
        guard isEnabled else { return }
        window?.makeFirstResponder(self)
        surface.input(event,1)
    }
    override func mouseDragged(with event: NSEvent) { surface.input(event,0) }
    override func mouseUp(with event: NSEvent) {
        let result = surface.input(event,2)
        guard isEnabled, result >= 0 else { return }
        if glassKind == 2 || glassKind == 4 { state = result > 0 ? .on : .off }
        sendAction(action,to:target)
    }
    override func cancelOperation(_ sender: Any?) {
        if initializedSkin { surface.input(nil,3) }
    }
    func refreshSkin() {
        guard initializedSkin else { return }
        surface.kind = glassKind
        surface.enabled = isEnabled
        surface.primary = keyEquivalent == "\r" || bezelColor != nil
        surface.destructive = contentTintColor == .systemRed
        if let symbolName { surface.label = "sf:" + symbolName }
        else { surface.label = title }
        if glassKind != 6 { surface.value = state == .on ? 1 : 0 }
        surface.paint()
    }
}

final class GlassSwitch: GlassButton {
    override init(frame: NSRect) {
        super.init(frame: frame)
        glassKind = 2
        title = ""
        setButtonType(.toggle)
        setAccessibilityRole(.checkBox)
    }
    required init?(coder: NSCoder) { fatalError() }
}

@MainActor
final class GlassSearchField: NSView {
    private let surface = GlassSurface(frame: .zero)
    let field = NSSearchField()
    private var area: NSTrackingArea?
    private var fieldMonitor: Any?
    private var fieldTimer: Timer?
    private var focused = false { didSet { refreshSkin() } }

    var placeholderString: String? {
        didSet { refreshSkin() }
    }
    var stringValue: String {
        get { field.stringValue }
        set {
            field.stringValue = newValue
            refreshSkin()
        }
    }
    var sendsSearchStringImmediately: Bool {
        get { field.sendsSearchStringImmediately }
        set { field.sendsSearchStringImmediately = newValue }
    }
    weak var delegate: NSSearchFieldDelegate? {
        get { field.delegate }
        set { field.delegate = newValue }
    }

    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }
    override var intrinsicContentSize: NSSize { NSSize(width: NSView.noIntrinsicMetric, height: 29) }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        clipsToBounds = false
        layer?.masksToBounds = false

        surface.kind = 5
        addSubview(surface)

        (field.cell as? NSSearchFieldCell)?.searchButtonCell = nil
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.controlSize = .regular
        field.font = .systemFont(ofSize: 13)
        field.alignment = .left
        field.placeholderString = ""
        field.maximumNumberOfLines = 1
        field.lineBreakMode = .byTruncatingTail
        field.translatesAutoresizingMaskIntoConstraints = true
        addSubview(field)

        let nc = NotificationCenter.default
        nc.addObserver(self, selector: #selector(textDidBeginEditing(_:)),
                       name: NSControl.textDidBeginEditingNotification, object: field)
        nc.addObserver(self, selector: #selector(textDidChange(_:)),
                       name: NSControl.textDidChangeNotification, object: field)
        nc.addObserver(self, selector: #selector(textDidEndEditing(_:)),
                       name: NSControl.textDidEndEditingNotification, object: field)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func setAccessibilityLabel(_ label: String?) {
        super.setAccessibilityLabel(label)
        field.setAccessibilityLabel(label)
    }

    override func layout() {
        super.layout()
        surface.fitControl(self)
        let h = ceil(field.cell?.cellSize.height ?? 17)
        let left: CGFloat = 32
        let right: CGFloat = 8
        let rect = NSRect(x: left,
                          y: round((bounds.height - h) / 2),
                          width: max(32, bounds.width - left - right),
                          height: h)
        if field.frame != rect { field.frame = rect }
        refreshSkin()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self, name: NSWindow.didResignKeyNotification, object: nil)
        if let fieldMonitor { NSEvent.removeMonitor(fieldMonitor); self.fieldMonitor = nil }
        fieldTimer?.invalidate()
        fieldTimer = nil
        guard let window else {
            focused = false
            return
        }
        NotificationCenter.default.addObserver(self, selector: #selector(lostKey),
                                               name: NSWindow.didResignKeyNotification, object: window)
        fieldMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self, let win = self.window, event.window === win else { return event }
            let p = self.convert(event.locationInWindow, from: nil)
            if self.bounds.contains(p) {
                if event.type == .leftMouseDown {
                    self.focused = true
                    self.beginFieldTracking(event)
                }
            } else if self.focused || self.field.currentEditor() != nil || win.firstResponder === self.field {
                win.makeFirstResponder(nil)
                self.focused = false
            }
            return event
        }
        surface.fitControl(self)
        refreshSkin()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard area == nil else { return }
        let tracking = NSTrackingArea(rect: .zero,
                                      options: [.inVisibleRect, .activeInKeyWindow, .mouseEnteredAndExited, .mouseMoved],
                                      owner: self)
        addTrackingArea(tracking)
        area = tracking
    }

    override func mouseEntered(with event: NSEvent) { surface.input(event, 0) }
    override func mouseMoved(with event: NSEvent) { surface.input(event, 0) }
    override func mouseExited(with event: NSEvent) { surface.input(event, 5) }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(field)
        focused = true
        beginFieldTracking(event)
    }

    private func beginFieldTracking(_ event: NSEvent) {
        fieldTimer?.invalidate()
        surface.input(event, 1)
        let timer = Timer(timeInterval: 1.0 / 90.0, repeats: true) { [weak self] timer in
            let tracking = MainActor.assumeIsolated {
                guard let self, let win = self.window, win.isKeyWindow else { return false }
                let down = NSEvent.pressedMouseButtons & 1 != 0
                let loc = win.mouseLocationOutsideOfEventStream
                self.surface.cursor = self.surface.convert(loc, from: nil)
                self.surface.input(nil, down ? 0 : 2)
                return down
            }
            if !tracking { timer.invalidate() }
        }
        fieldTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    @objc private func lostKey() {
        fieldTimer?.invalidate()
        fieldTimer = nil
        focused = false
        surface.input(nil, 3)
    }

    @objc private func textDidBeginEditing(_ note: Notification) { focused = true }
    @objc private func textDidChange(_ note: Notification) { refreshSkin() }
    @objc private func textDidEndEditing(_ note: Notification) { focused = false }

    private func refreshSkin() {
        let currentText = field.currentEditor()?.string ?? field.stringValue
        surface.kind = 5
        surface.enabled = field.isEnabled
        surface.primary = focused
        surface.label = currentText.isEmpty ? (placeholderString ?? "") : ""
        surface.paint()
    }
}

// In-window glass presentation. The sampled region is the app's own content
// under the panel, captured before insertion. No desktop capture permission.
private final class PopoverHostView: NSView {
    var closing = false
    override func hitTest(_ point: NSPoint) -> NSView? { closing ? nil : super.hitTest(point) }
}

@MainActor
final class GlassPopover: NSObject {
    var contentViewController: NSViewController?
    var onClose: (() -> Void)?
    var transient = true
    private var panel: PopoverHostView?
    private var closingPanel: PopoverHostView?
    private var child: NSPanel?
    private var openAnchorPoint: NSPoint?
    private var openScale: CGFloat = 0.91

    static func galleryFrame(target: NSRect, size: NSSize, screen: NSRect) -> NSRect {
        let area = screen.insetBy(dx:8,dy:8)
        let right = target.maxX + 8
        let left = target.minX - size.width - 8
        let x = right + size.width <= area.maxX ? right : left
        return NSRect(x:max(area.minX,min(x,area.maxX-size.width)).rounded(),
                      y:max(area.minY,min(target.midY-size.height/2,area.maxY-size.height)).rounded(),
                      width:size.width,height:size.height)
    }
    private var monitor: Any?
    var isShown: Bool { panel?.superview != nil }
    private weak var anchor: NSView?
    private weak var previousResponder: NSResponder?
    func show(relativeTo rect: NSRect, of anchor: NSView, preferredEdge: NSRectEdge) {
        if isShown { close(); return }
        if let old = closingPanel {
            old.layer?.removeAllAnimations()
            old.removeFromSuperview()
            closingPanel = nil
        }
        guard let win = anchor.window, let root = win.contentView, let body = contentViewController?.view else { return }
        self.anchor = anchor
        let target = root.convert(rect, from: anchor)
        let size = body.frame.size
        let width = size.width, height = size.height
        let side = preferredEdge == .maxX
        let right = target.maxX + 8
        let importing = contentViewController is ImportViewController
        let x = side ? (right + width < root.bounds.maxX - 8 ? right : target.minX - width - 8)
                     : target.midX - (importing ? 26 : width/2)
        let gap:CGFloat = importing ? 15 : 6
        let below = root.isFlipped ? target.maxY + gap : target.minY - height - gap
        let above = root.isFlipped ? target.minY - height - gap : target.maxY + gap
        let y = side ? target.midY-height/2 : (below > 6 && below + height < root.bounds.maxY-6 ? below : above)
        var frame = NSRect(x: min(max(8,x),root.bounds.width-width-8),y:min(max(8,y),root.bounds.height-height-8),width:width,height:height).integral
        let gallery = contentViewController as? GalleryActionsController
        if gallery != nil {
            let screenTarget = win.convertToScreen(anchor.convert(rect, to:nil))
            let screen = NSScreen.screens.first { $0.frame.contains(NSPoint(x:screenTarget.midX,y:screenTarget.midY)) } ?? win.screen
            guard let screen else { return }
            let placement = Self.galleryFrame(target:screenTarget,size:size,screen:screen.visibleFrame)
            frame = root.convert(win.convertFromScreen(placement),from:nil)
            let window = NSPanel(contentRect:placement.insetBy(dx:-36,dy:-36),
                styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
            window.isReleasedWhenClosed = false
            window.acceptsMouseMovedEvents = true
            window.hidesOnDeactivate = false
            window.appearance = root.effectiveAppearance
            window.contentView?.wantsLayer = true
            child = window
        }
        let host = PopoverHostView(frame: child == nil ? frame : NSRect(x:36,y:36,width:width,height:height))
        host.wantsLayer = true
        let glass = (body as? GlassSurface) ?? GlassSurface(frame: host.bounds)
        if gallery == nil { glass.kind = 1 }
        if importing {
            host.clipsToBounds = false
            glass.primary = true
            glass.frame = host.bounds.insetBy(dx:-16,dy:-16)
            glass.anchor = host.bounds.offsetBy(dx:16,dy:16)
            let localY = root.isFlipped ? frame.maxY - target.midY : target.midY - frame.minY
            glass.cursor = NSPoint(x: target.midX - frame.minX + 16, y: localY + 16)
        }
        if let source = root.subviews.first {
            let crop = importing ? frame.insetBy(dx:-16,dy:-16) : frame
            glass.texture = GlassSurface.sample(source,rect:source.convert(crop,from:root),scale:win.backingScaleFactor)
        }
        host.addSubview(glass)
        body.frame = host.bounds
        body.wantsLayer = true
        if body !== glass { host.addSubview(body) }
        host.layer?.shadowPath = CGPath(roundedRect: host.bounds.insetBy(dx: 1,dy: 1),cornerWidth: 21,cornerHeight: 21,transform: nil)
        host.layer?.shadowOffset = CGSize(width: 0,height: -5)
        host.layer?.shadowRadius = 15
        host.layer?.shadowOpacity = 0.26
        host.layer?.masksToBounds = false
        previousResponder = win.firstResponder
        panel = host
        openScale = importing ? 0.86 : 0.91
        openAnchorPoint = importing ? NSPoint(x: target.midX, y: target.midY) : nil
        if let child {
            child.contentView?.addSubview(host)
            win.addChildWindow(child,ordered:.above)
            child.orderFront(nil)
        } else { root.addSubview(host) }
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let spring = CASpringAnimation(keyPath: "transform.scale")
            let scale = openScale
            spring.fromValue = scale; spring.toValue = 1
            spring.mass = 1; spring.damping = 29; spring.stiffness = 405
            spring.duration = spring.settlingDuration
            if importing, let layer = host.layer, let move = spring.copy() as? CASpringAnimation {
                // Keep the toolbar button fixed in the opening transform, even after edge clamping.
                let pivot = layer.position
                move.keyPath = "position"
                move.fromValue = NSPoint(x: pivot.x + (target.midX - pivot.x) * (1 - scale),
                                         y: pivot.y + (target.midY - pivot.y) * (1 - scale))
                move.toValue = pivot
                layer.add(move, forKey: "openFromImportButton")
            }
            host.layer?.add(spring, forKey: "open")
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0; fade.toValue = 1; fade.duration = 0.14
            host.layer?.add(fade, forKey: "fade")
        }
        let nc = NotificationCenter.default
        for name in [NSWindow.didResignKeyNotification,NSWindow.willCloseNotification,NSWindow.willStartLiveResizeNotification] {
            nc.addObserver(self, selector: #selector(windowChanged), name: name, object: win)
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown,.leftMouseUp,.leftMouseDragged,.mouseMoved,.rightMouseDown,.keyDown,.scrollWheel]) { [weak self] event in
            guard let self, let panel = self.panel, let win = panel.window else { return event }
            if let gallery {
                if event.type != .keyDown && event.window !== win {
                    if [.leftMouseDown,.rightMouseDown,.scrollWheel].contains(event.type) {
                        self.close()
                        return event.type == .leftMouseDown ? nil : event
                    }
                    if event.type == .mouseMoved {
                        glass.cursor = NSPoint(x:-1,y:-1)
                        glass.input(nil,0)
                    }
                    return event
                }
                let type: Int32
                switch event.type {
                case .leftMouseDown: type = 1
                case .leftMouseUp: type = 2
                case .keyDown: type = 4
                case .rightMouseDown,.scrollWheel: self.close(); return event
                default: type = 0
                }
                let result = glass.input(event,type)
                if result > 0 { gallery.choose(Int(result)-1) }
                else if !glass.menuOpen { self.close() }
                return nil
            }
            guard event.window === win else { return event }
            if [.mouseMoved,.leftMouseUp,.leftMouseDragged].contains(event.type) { return event }
            if event.type == .keyDown {
                if event.keyCode == 53 { self.close(); return nil }
                return event
            }
            if !panel.bounds.contains(panel.convert(event.locationInWindow, from: nil)), self.transient {
                let anchorClick = self.anchor.map { $0.bounds.contains($0.convert(event.locationInWindow, from: nil)) } ?? false
                self.close()
                if anchorClick && event.type == .leftMouseDown { return nil }
            }
            return event
        }
    }
    @objc private func windowChanged(_ notification: Notification) {
        if transient || notification.name == NSWindow.willCloseNotification { close() }
    }
    func close() {
        guard let panel else { return }
        let window = panel.window
        NotificationCenter.default.removeObserver(self)
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        self.panel = nil
        if let field = window?.firstResponder as? NSView, field.isDescendant(of: panel) { window?.makeFirstResponder(previousResponder) }
        let finishCleanup = { [weak self, weak panel] in
            guard let panel else { return }
            if let body = self?.contentViewController?.view, body.superview === panel {
                body.removeFromSuperview()
            }
            panel.removeFromSuperview()
            if self?.closingPanel === panel { self?.closingPanel = nil }
        }
        if let child {
            finishCleanup()
            child.parent?.removeChildWindow(child)
            child.orderOut(nil)
            self.child = nil
            onClose?()
            return
        }
        onClose?()
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, let layer = panel.layer else {
            finishCleanup()
            return
        }
        if let old = closingPanel {
            old.layer?.removeAllAnimations()
            old.removeFromSuperview()
        }
        panel.closing = true
        closingPanel = panel
        let scale = openScale
        let anchorPoint = openAnchorPoint
        let timing = CAMediaTimingFunction(controlPoints: 0.32, 0.0, 0.67, 1.0)
        let duration: CFTimeInterval = 0.17
        let currentScale = (layer.presentation()?.value(forKeyPath: "transform.scale") as? CGFloat) ?? 1
        let currentOpacity = layer.presentation()?.opacity ?? layer.opacity
        let currentPos = layer.presentation()?.position ?? layer.position
        let pivot = layer.position
        let targetPos = anchorPoint.map {
            NSPoint(x: pivot.x + ($0.x - pivot.x) * (1 - scale),
                    y: pivot.y + ($0.y - pivot.y) * (1 - scale))
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        CATransaction.setCompletionBlock {
            Task { @MainActor in
                guard self.closingPanel === panel else { return }
                finishCleanup()
            }
        }
        layer.removeAllAnimations()
        layer.transform = CATransform3DMakeScale(scale, scale, 1)
        if let targetPos { layer.position = targetPos }
        layer.opacity = 0
        let scaleAnim = CABasicAnimation(keyPath: "transform.scale")
        scaleAnim.fromValue = currentScale
        scaleAnim.toValue = scale
        scaleAnim.duration = duration
        scaleAnim.timingFunction = timing
        layer.add(scaleAnim, forKey: "closeScale")
        if let targetPos {
            let moveAnim = CABasicAnimation(keyPath: "position")
            moveAnim.fromValue = currentPos
            moveAnim.toValue = targetPos
            moveAnim.duration = duration
            moveAnim.timingFunction = timing
            layer.add(moveAnim, forKey: "closeToImportButton")
        }
        let fadeAnim = CABasicAnimation(keyPath: "opacity")
        fadeAnim.fromValue = currentOpacity
        fadeAnim.toValue = Float(0)
        fadeAnim.duration = 0.13
        fadeAnim.timingFunction = timing
        layer.add(fadeAnim, forKey: "closeFade")
        CATransaction.commit()
    }
}

// The button keeps a stable drawable. Only the independent menu layer
// fades, so a large menu texture never gets scaled into the closed button.
final class GlassPicker: GlassButton {
    var preferredWidth: CGFloat? { didSet { invalidateIntrinsicContentSize() } }
    override var intrinsicContentSize: NSSize {
        var size = super.intrinsicContentSize
        if let preferredWidth { size.width = preferredWidth }
        return size
    }
    private var choices: [String] = []
    private(set) var indexOfSelectedItem = -1
    private var monitor: Any?
    private var popup: GlassSurface?
    func addItems(withTitles values: [String]) {
        glassKind = 6
        choices = values
        surface.choices(values)
    }
    func selectItem(at index: Int) {
        guard choices.indices.contains(index) else { return }
        indexOfSelectedItem = index
        surface.value = CGFloat(index+1)
        title = choices[index]
    }
    override func mouseDown(with event: NSEvent) { open(event) }
    override func performClick(_ sender: Any?) { open(nil) }
    override func keyDown(with event: NSEvent) {
        if [36,49,125,126].contains(event.keyCode) { open(event) }
        else { super.keyDown(with:event) }
    }
    override func cancelOperation(_ sender: Any?) {
        super.cancelOperation(sender)
        finish()
    }
    private func open(_ event: NSEvent?) {
        guard isEnabled, monitor == nil, let root = window?.contentView else { return }
        window?.makeFirstResponder(self)
        let frame = root.convert(bounds,from:self).insetBy(dx:-150,dy:-CGFloat(choices.count*34+40)).intersection(root.bounds)
        let layer = GlassSurface(frame:frame)
        popup = layer
        layer.kind = 6
        layer.primary = true
        layer.value = CGFloat(indexOfSelectedItem+1)
        layer.choices(choices)
        if let source = root.subviews.first {
            layer.texture = GlassSurface.sample(source,rect:source.convert(frame,from:root),scale:window?.backingScaleFactor ?? 1)
        }
        root.addSubview(layer)
        let button = layer.convert(bounds,from:self)
        layer.anchor = NSRect(x:button.minX+1,y:button.midY-12,width:button.width-2,height:24)
        layer.paint()
        layer.input(event,event?.type == .leftMouseDown ? 1 : 4)
        guard layer.menuOpen else { finish(); return }
        monitor = NSEvent.addLocalMonitorForEvents(matching:[.leftMouseDown,.leftMouseUp,.leftMouseDragged,.rightMouseDown,.mouseMoved,.keyDown,.scrollWheel]) { [weak self] event in
            guard let self else { return event }
            guard event.window === self.window, event.type != .rightMouseDown, event.type != .scrollWheel else {
                self.cancelOperation(nil)
                return event
            }
            let type: Int32
            switch event.type {
            case .leftMouseDown: type = 1
            case .leftMouseUp: type = 2
            case .keyDown: type = 4
            default: type = 0
            }
            let result = layer.input(event,type)
            if !layer.menuOpen { self.finish() }
            if result > 0 {
                self.selectItem(at:Int(result)-1)
                self.sendAction(self.action,to:self.target)
            }
            return nil
        }
    }
    private func finish() {
        if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
        guard let layer = popup else { return }
        popup = nil
        layer.frozen = true
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || window?.isKeyWindow != true {
            layer.removeFromSuperview()
        } else {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.12
                context.timingFunction = CAMediaTimingFunction(name:.easeOut)
                layer.animator().alphaValue = 0
            } completionHandler: {
                Task { @MainActor in layer.removeFromSuperview() }
            }
        }
    }
}
