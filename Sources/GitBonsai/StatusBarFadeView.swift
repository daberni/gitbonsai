import AppKit

/// Fades the history out towards the window's bottom edge, so the status bar's texts stay readable over the rows that scroll underneath.
/// It is drawn here because AppKit offers its scroll edge effect only to bars attached to its own split view or title bar.
final class StatusBarFadeView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let cover = Theme.surface0.withAlphaComponent(Theme.Window.statusBarCover)
        let barTop = Theme.Window.statusBar / bounds.height
        NSGradient(colorsAndLocations: (cover, 0), (cover, barTop), (Theme.surface0.withAlphaComponent(0), 1))?.draw(in: bounds, angle: 90)
    }

    /// Clicks go to the rows that show through.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}
