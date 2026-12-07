import GitBonsaiCore
import AppKit

/// A sentence above the lines about the file as a whole, such as "Line endings: LF → CRLF".
final class DiffNoticeView: NSView {
    var text = "" { didSet { needsDisplay = true } }
    /// Room a glass panel covers at the leading side; the ground runs underneath, the text keeps beside it.
    var leadingInset: CGFloat = 0 { didSet { needsDisplay = true } }

    override var isFlipped: Bool { true }

    /// Where the text of the hunk headers and notices starts: after the number columns.
    static var textX: CGFloat { 2 * Theme.Diff.numberColumn + Theme.Diff.textInset }

    override func draw(_ dirtyRect: NSRect) {
        // The hunk header below draws the dividing line.
        Theme.surface1.setFill()
        bounds.fill()
        let label = NSAttributedString(string: text, attributes: [.font: Theme.caption, .foregroundColor: Theme.inkMuted])
        label.draw(at: CGPoint(x: Self.textX + leadingInset, y: (bounds.height - label.size().height) / 2))
    }
}
