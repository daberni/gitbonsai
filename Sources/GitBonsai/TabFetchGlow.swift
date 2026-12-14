import AppKit
import QuartzCore

/// Warm light inside a tab while its repository fetches: a dim, wide base and a bright, narrow head from just below the tab's top edge, held within the tab's outline; the head lights the tab's rim where it is.
/// The head shows how far the fetch has come, moving from the tab's left to its right with git's progress. While git reports no share yet, and when the progress stalls, the head pulses shallowly where it is; when the fetch ends it sweeps to the right and the glow fades out. With Reduce Motion the head jumps instead of gliding and stays still. Drawn by Core Animation, so a running fetch costs no redraws of the tab row.
final class TabFetchGlow: NSView {
    private typealias G = Theme.Tabs.Glow
    private typealias P = Theme.Tabs.Glow.Progress
    /// Carries the enter and exit, so they combine with the pulse inside instead of replacing it.
    private let envelope = CALayer()
    /// The steady body of the light.
    private let base = CAGradientLayer()
    private let baseMask = CAShapeLayer()
    /// Pulses as a whole, so the head and the rim it lights follow each other.
    private let bloom = CALayer()
    private let head = CAGradientLayer()
    private let headMask = CAShapeLayer()
    private let rim = CAGradientLayer()
    private let rimMask = CAShapeLayer()
    private var stallTimer: Timer?
    private var isPulsing = false

    /// The tab's outline in this view's coordinates, open at the bottom where the active tab joins the toolbar.
    var outline: CGPath? { didSet { needsLayout = true } }
    /// Where the glow is brightest, in points from this view's top.
    var sourceY: CGFloat = 0 { didSet { needsLayout = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(envelope)
        envelope.addSublayer(base)
        envelope.addSublayer(bloom)
        envelope.opacity = 0
        bloom.addSublayer(head)
        bloom.addSublayer(rim)
        base.mask = baseMask
        head.mask = headMask
        rim.mask = rimMask
        rimMask.fillColor = nil
        rimMask.strokeColor = NSColor.black.cgColor
        rimMask.lineWidth = G.rimWidth
        isHidden = true
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    var isActive = false {
        didSet {
            guard isActive != oldValue else { return }
            if isActive {
                isHidden = false
                progress = nil
                CATransaction.begin()
                CATransaction.setDisableActions(true)
                for layer in [bloom, head, rim] { layer.removeAllAnimations() }
                bloom.opacity = 1
                CATransaction.commit()
                update()
                setPulsing(true)
            } else {
                stallTimer?.invalidate()
                setPulsing(false)
                moveHead(to: 1, duration: P.sweepDuration)
            }
            transition()
        }
    }

    /// How far the fetch has come, between 0 and 1; nil while git reports no share yet.
    var progress: Double? {
        didSet {
            guard progress != oldValue, isActive else { return }
            moveHead(to: progress ?? 0, duration: P.glideDuration)
            setPulsing(progress == nil)
            // The head pulses again once the progress has not moved for a while: a hanging remote looks different from one that delivers.
            stallTimer?.invalidate()
            guard progress != nil else { return }
            stallTimer = Timer.scheduledTimer(withTimeInterval: P.stallAfter, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.setPulsing(true) }
            }
        }
    }

    override func layout() {
        super.layout()
        update()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        update()
    }

    /// Geometry and colours; leaves running movements and pulses alone.
    private func update() {
        guard isActive else { return }
        var colour = NSColor.orange
        effectiveAppearance.performAsCurrentDrawingAppearance { colour = G.colour.usingColorSpace(.sRGB) ?? colour }
        let isDark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let clear = colour.withAlphaComponent(0).cgColor
        let glowAlpha = isDark ? G.glowAlpha.dark : G.glowAlpha.light
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for layer in [envelope, bloom, base, baseMask, head, headMask, rim, rimMask] { layer.frame = bounds }
        rimMask.path = outline
        // Held within the tab, so it reads as the tab lighting up rather than a haze over its neighbours; fades out before the toolbar.
        baseMask.path = outline
        headMask.path = outline
        base.type = .radial
        base.startPoint = CGPoint(x: 0.5, y: source)
        base.endPoint = CGPoint(x: 1, y: source + (1 - source) * G.reach)
        base.colors = [colour.withAlphaComponent(glowAlpha * (isDark ? G.baseShare.dark : G.baseShare.light)).cgColor, clear]
        head.type = .radial
        head.colors = [colour.withAlphaComponent(min(glowAlpha * (isDark ? G.headBoost.dark : G.headBoost.light), 1)).cgColor, clear]
        // The rim catches the head's light: bright where the head is, fading along the outline.
        rim.type = .radial
        rim.colors = [colour.withAlphaComponent(isDark ? G.rimAlpha.dark : G.rimAlpha.light).cgColor, clear]
        place(at: headX(for: progress ?? 0))
        CATransaction.commit()
    }

    private var source: CGFloat { bounds.height > 0 ? sourceY / bounds.height : 0 }

    private func headX(for share: Double) -> CGFloat {
        P.start + (P.end - P.start) * CGFloat(min(max(share, 0), 1))
    }

    private func points(at x: CGFloat) -> (headStart: CGPoint, headEnd: CGPoint, rimEnd: CGPoint) {
        (CGPoint(x: x, y: source), CGPoint(x: x + G.headWidth, y: source + (1 - source) * G.reach * G.headReach), CGPoint(x: x + G.rimReach, y: 1))
    }

    private func place(at x: CGFloat) {
        let (headStart, headEnd, rimEnd) = points(at: x)
        head.startPoint = headStart
        head.endPoint = headEnd
        rim.startPoint = headStart
        rim.endPoint = rimEnd
    }

    /// Glides the head from where it shows now, so a new value while it moves turns it without a jump.
    private func moveHead(to share: Double, duration: CFTimeInterval) {
        let from = ((head.presentation() ?? head).startPoint).x
        let to = headX(for: share)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        place(at: to)
        CATransaction.commit()
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion, from != to else { return }
        let (fromHeadStart, fromHeadEnd, fromRimEnd) = points(at: from)
        let (toHeadStart, toHeadEnd, toRimEnd) = points(at: to)
        for (layer, key, start, end) in [(head, "startPoint", fromHeadStart, toHeadStart), (head, "endPoint", fromHeadEnd, toHeadEnd), (rim, "startPoint", fromHeadStart, toHeadStart), (rim, "endPoint", fromRimEnd, toRimEnd)] {
            let glide = CABasicAnimation(keyPath: key)
            glide.fromValue = NSValue(point: start)
            glide.toValue = NSValue(point: end)
            glide.duration = duration
            glide.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            layer.add(glide, forKey: key)
        }
    }

    /// A shallow pulse of the head while nothing moves; settles back to full when the progress moves again.
    private func setPulsing(_ pulsing: Bool) {
        guard pulsing != isPulsing else { return }
        isPulsing = pulsing
        let shown = (bloom.presentation() ?? bloom).opacity
        bloom.removeAnimation(forKey: "pulse")
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        bloom.opacity = pulsing && reduceMotion ? Float((1 + P.pulseFaintest) / 2) : 1
        CATransaction.commit()
        guard !reduceMotion else { return }
        guard pulsing else {
            let settle = CABasicAnimation(keyPath: "opacity")
            settle.fromValue = shown
            settle.toValue = 1
            settle.duration = P.glideDuration
            bloom.add(settle, forKey: "settle")
            return
        }
        let pulse = CABasicAnimation(keyPath: "opacity")
        pulse.fromValue = 1
        pulse.toValue = P.pulseFaintest
        pulse.duration = P.pulsePeriod / 2
        pulse.autoreverses = true
        pulse.repeatCount = .infinity
        pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        bloom.add(pulse, forKey: "pulse")
    }
}

extension TabFetchGlow {
    /// Fades the envelope in or out from its opacity on screen now, so a fetch that ends during the fade-in or starts again during the fade-out turns around without a jump. The fade-out waits for the head's sweep to the right.
    private func transition() {
        let shown = isActive
        let fromOpacity = (envelope.presentation() ?? envelope).opacity
        envelope.removeAllAnimations()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        envelope.opacity = shown ? 1 : 0
        CATransaction.commit()

        CATransaction.begin()
        CATransaction.setCompletionBlock { [weak self] in
            guard let self, !self.isActive, self.envelope.animationKeys() == nil else { return }
            self.isHidden = true
        }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = fromOpacity
        fade.toValue = envelope.opacity
        // Out takes as long as the light that is left needs, so a faint glow does not linger and a bright one does not vanish abruptly.
        fade.duration = shown ? G.fadeDuration : G.fadeDuration * CFTimeInterval(fromOpacity)
        if !shown, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            fade.beginTime = CACurrentMediaTime() + P.sweepDuration
            fade.fillMode = .backwards
        }
        fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        envelope.add(fade, forKey: "transition")
        CATransaction.commit()
    }
}
