import AppKit

/// One destination per wheel burst. Position and velocity stay in points and points per second.
struct WheelMotion {
    private(set) var position: CGFloat
    private var destination: CGFloat
    private var velocity: CGFloat = 0
    private var lastDelta: CGFloat = 0
    private var lastInput: TimeInterval = 0
    private var lastFrame: TimeInterval

    init(position: CGFloat, now: TimeInterval) {
        self.position = position
        destination = position
        lastFrame = now
    }

    mutating func push(_ delta: CGFloat, viewport: CGFloat, limits: ClosedRange<CGFloat>, now: TimeInterval) {
        if delta * lastDelta < 0 {
            // A reversal should move into the document even during a deep stretch.
            destination = min(limits.upperBound, max(limits.lowerBound, position))
            velocity = 0
        }
        lastDelta = delta
        lastInput = now
        // Bound queued travel even when the wheel driver accelerates long bursts.
        destination = min(position + viewport, max(position - viewport, destination + delta))
    }

    /// Returns true while another frame is needed. Re-evaluate the edges as the catalog grows.
    mutating func advance(now: TimeInterval, viewport: CGFloat, limits: ClosedRange<CGFloat>) -> Bool {
        let dt = max(0, now - lastFrame)
        lastFrame += dt
        let edge = min(limits.upperBound, max(limits.lowerBound, destination))
        var goal = edge
        let excess = destination - edge
        let age = now - lastInput
        // Let a fast flick reach the edge before releasing the spring.
        let approaching = excess * (position - edge) < 0
        if age < 0.10 || (approaching && age < 0.25) {
            let pull = excess * 0.55
            let limit = max(1, min(60, viewport * 0.12))
            goal += pull / (1 + abs(pull) / limit)
        } else {
            destination = edge
        }

        // Exact critically damped spring step, independent of the display refresh rate.
        let rate: CGFloat = 26
        let offset = position - goal
        let slope = velocity + rate * offset
        let decay = exp(-rate * dt)
        position = goal + (offset + slope * dt) * decay
        velocity = (velocity - rate * slope * dt) * decay
        if goal == edge, abs(position - edge) < 0.15, abs(velocity) < 3 {
            position = edge
            return false
        }
        return true
    }
}

/// Smooth discrete vertical wheel ticks. AppKit handles precision devices and gestures.
class ElasticScrollView: NSScrollView {
    private var motion: WheelMotion?
    private var appliedY: CGFloat = 0
    private var stopClock: (() -> Void)?

    private var verticalLimits: ClosedRange<CGFloat>? {
        let clip = contentView
        var proposed = clip.bounds
        proposed.origin.y = clip.documentRect.minY - proposed.height
        let top = clip.constrainBoundsRect(proposed).minY
        proposed.origin.y = clip.documentRect.maxY
        let bottom = clip.constrainBoundsRect(proposed).minY
        return top < bottom ? top...bottom : nil
    }

    static func handlesWheel(_ event: NSEvent, reduceMotion: Bool) -> Bool {
        !reduceMotion && !event.hasPreciseScrollingDeltas &&
            event.phase.isEmpty && event.momentumPhase.isEmpty &&
            event.modifierFlags.isDisjoint(with: [.control, .command, .shift, .option]) &&
            event.scrollingDeltaX == 0 && event.scrollingDeltaY != 0 && event.scrollingDeltaY.isFinite
    }

    override func scrollWheel(with event: NSEvent) {
        guard Self.handlesWheel(event, reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion),
              window != nil, documentView != nil, contentView.bounds.height > 0,
              !isHiddenOrHasHiddenAncestor, let limits = verticalLimits else {
            stopWheel()
            super.scrollWheel(with: event)
            return
        }
        let clip = contentView
        let now = CACurrentMediaTime()
        if motion == nil || appliedY != clip.bounds.minY {
            appliedY = clip.bounds.minY
            motion = WheelMotion(position: appliedY, now: now)
        }
        let step = min(48, max(32, verticalLineScroll))
        let delta = event.scrollingDeltaY * (clip.isFlipped ? -step : step)
        motion?.push(delta, viewport: clip.bounds.height, limits: limits, now: now)
        if stopClock == nil { startClock() }
    }

    /// Search and tab changes must also cancel motion before its first frame.
    func scrollImmediately(to point: NSPoint) {
        stopWheel()
        contentView.scroll(to: point)
        reflectScrolledClipView(contentView)
    }

    private func tick(at time: TimeInterval) {
        let clip = contentView
        guard var motion, let window, window.isVisible, !isHiddenOrHasHiddenAncestor,
              clip.bounds.minY == appliedY, let limits = verticalLimits,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            stopWheel()
            return
        }
        let running = motion.advance(now: time, viewport: clip.bounds.height, limits: limits)
        self.motion = motion
        // Keep the spring continuous but avoid redrawing text and covers between device pixels.
        let scale = window.backingScaleFactor
        let y = running ? (motion.position * scale).rounded() / scale : motion.position
        if y != appliedY {
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: y))
            appliedY = clip.bounds.minY
            reflectScrolledClipView(clip)
        }
        if !running { stopWheel() }
    }

    private func stopWheel() {
        guard motion != nil else { return }
        stopClock?()
        stopClock = nil
        motion = nil
        let clip = contentView
        let origin = clip.constrainBoundsRect(clip.bounds).origin
        if origin != clip.bounds.origin {
            clip.scroll(to: origin)
            reflectScrolledClipView(clip)
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow !== window { stopWheel() }
        super.viewWillMove(toWindow: newWindow)
    }

    override func viewDidHide() {
        stopWheel()
        super.viewDidHide()
    }

    private func startClock() {
        if #available(macOS 14, *) {
            let target = FrameTarget()
            target.view = self
            let link = displayLink(target: target, selector: #selector(FrameTarget.tick(_:)))
            link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
            link.add(to: .main, forMode: .common)
            stopClock = { link.invalidate() }
        } else {
            let timer = Timer(timeInterval: 1 / 60, repeats: true) { [weak self] timer in
                guard let self else { timer.invalidate(); return }
                MainActor.assumeIsolated { self.tick(at: CACurrentMediaTime()) }
            }
            RunLoop.main.add(timer, forMode: .common)
            stopClock = { timer.invalidate() }
        }
    }

    @available(macOS 14, *)
    private final class FrameTarget: NSObject {
        weak var view: ElasticScrollView?
        @MainActor @objc func tick(_ link: CADisplayLink) {
            guard let view else { link.invalidate(); return }
            view.tick(at: link.targetTimestamp)
        }
    }
}
