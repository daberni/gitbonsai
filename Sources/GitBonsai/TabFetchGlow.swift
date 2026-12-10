import AppKit
import QuartzCore

/// Warm light over a tab while its repository fetches: a glow from just below the tab's top edge that spills softly past it and lights the tab's rim.
/// It fades in from nothing when a fetch starts, breathes slowly while it runs, and fades out when it ends; with Reduce Motion it stays still between the fades. Drawn by Core Animation, so a running fetch costs no redraws of the tab row.
final class TabFetchGlow: NSView {
    private typealias G = Theme.Tabs.Glow
    /// Carries the enter and exit, so they combine with the breathing of `bloom` instead of replacing it.
    private let envelope = CALayer()
    /// Breathes as a whole, so glow and rim brighten together.
    private let bloom = CALayer()
    private let glow = CAGradientLayer()
    private let rim = CAGradientLayer()
    private let rimMask = CAShapeLayer()

    /// The tab's outline in this view's coordinates, open at the bottom where the active tab joins the toolbar.
    var outline: CGPath? { didSet { needsLayout = true } }
    /// Where the glow is brightest, in points from this view's top; below the top so the light also fades upward instead of being cut off there.
    var sourceY: CGFloat = 0 { didSet { needsLayout = true } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(envelope)
        envelope.addSublayer(bloom)
        envelope.opacity = 0
        bloom.addSublayer(glow)
        bloom.addSublayer(rim)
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
            if isActive { isHidden = false }
            update()
            transition()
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

    private func update() {
        // A fetch that ends keeps the breathing's brightness of this moment, so the fade-out starts where the glow is instead of jumping back to full.
        let shownOpacity = (bloom.presentation() ?? bloom).opacity
        bloom.removeAllAnimations()
        guard isActive else {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            bloom.opacity = shownOpacity
            CATransaction.commit()
            return
        }
        var colour = NSColor.orange
        effectiveAppearance.performAsCurrentDrawingAppearance { colour = G.colour.usingColorSpace(.sRGB) ?? colour }
        let clear = colour.withAlphaComponent(0).cgColor
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for layer in [envelope, bloom, glow, rim, rimMask] { layer.frame = bounds }
        rimMask.path = outline
        // Unclipped, and faded out at this view's sides and before the toolbar, so the light ends nowhere in a hard edge.
        let source = bounds.height > 0 ? sourceY / bounds.height : 0
        glow.type = .radial
        glow.startPoint = CGPoint(x: 0.5, y: source)
        glow.endPoint = CGPoint(x: 1, y: source + (1 - source) * G.reach)
        glow.colors = [colour.withAlphaComponent(G.glowAlpha).cgColor, clear]
        // The rim catches the same light: bright over the top, fading down the sides.
        rim.type = .radial
        rim.startPoint = CGPoint(x: 0.5, y: source)
        rim.endPoint = CGPoint(x: 1, y: 1)
        rim.colors = [colour.withAlphaComponent(G.rimAlpha).cgColor, clear]
        CATransaction.commit()

        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            bloom.opacity = Float((1 + G.faintest) / 2)
            return
        }
        bloom.opacity = 1
        // Slow enough to read as a state, not an alert.
        let breathe = CABasicAnimation(keyPath: "opacity")
        breathe.fromValue = G.faintest
        breathe.toValue = 1
        breathe.duration = G.period / 2
        breathe.autoreverses = true
        breathe.repeatCount = .infinity
        breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        bloom.add(breathe, forKey: "breathe")
    }
}

extension TabFetchGlow {
    /// Fades the envelope in or out from its opacity on screen now, so a fetch that ends during the fade-in or starts again during the fade-out turns around without a jump.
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
        let visible = CFTimeInterval(fromOpacity * (bloom.presentation() ?? bloom).opacity)
        fade.duration = shown ? G.fadeDuration : G.fadeDuration * visible
        fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        envelope.add(fade, forKey: "transition")
        CATransaction.commit()
    }
}
