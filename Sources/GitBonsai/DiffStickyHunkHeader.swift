import AppKit

/// A copy of the header of the hunk at the top of the diff, pinned there while the hunk's own header is scrolled out. It carries the same label and buttons, so the hunk can be staged without scrolling back.
@MainActor
final class DiffStickyHunkHeader {
    let view = DiffHunkView()
    /// The hunk the pinned header shows, nil while none is pinned.
    private(set) var hunk: Int?

    init() {
        view.isHidden = true
        view.setAccessibilityIdentifier("diff.hunk.sticky")
    }

    /// Shows the header for `pin`, set up anew only when it changes to another hunk.
    func show(_ pin: StickyHeaderLayout.Pin?, x: CGFloat, width: CGFloat, currentHunk: Int?, configure: (DiffHunkView, Int) -> Void) {
        guard let pin else {
            view.isHidden = true
            hunk = nil
            return
        }
        if hunk != pin.section {
            hunk = pin.section
            configure(view, pin.section)
        }
        view.isCurrent = pin.section == currentHunk
        view.frame = CGRect(x: x, y: pin.y, width: width, height: Theme.Diff.hunkHeight)
        view.isHidden = false
    }

    /// Sets the header up again, such as after its hunk's selection or the options changed.
    func reconfigure(_ configure: (DiffHunkView, Int) -> Void) {
        if let hunk { configure(view, hunk) }
    }

    /// Forgets the hunk, whose content may have changed with a reload.
    func reset() {
        view.isHidden = true
        hunk = nil
    }
}
