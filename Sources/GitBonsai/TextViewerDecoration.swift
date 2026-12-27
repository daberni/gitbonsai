import GitBonsaiCore
import AppKit

/// How the caller wants one line to look: washes behind it and in the gutter, marked parts and markers for what is not visible.
struct TextViewerDecoration {
    struct Mark {
        /// UTF-16 columns of the line.
        let columns: Range<Int>
        let tint: NSColor
    }

    var wash: NSColor?
    var gutterWash: NSColor?
    /// A hairline centred on the line's top or bottom edge, across text and gutter, so it meets a stroke drawn along that edge; for lines removed between two lines.
    /// Diagonal stripes over the wash, a cue that does not rely on hue, such as for an open conflict.
    var hatch: NSColor?
    var ruleAbove: NSColor?
    var ruleBelow: NSColor?
    var marks: [Mark] = []
    /// Faint markers for tabs, trailing spaces and characters without a glyph.
    var showsInvisibles = false
    /// The line ended with CR LF, drawn as `␍` while invisibles show.
    var carriageReturn = false
    /// No newline follows the line.
    var missingNewline = false
}

/// A column left of the text that draws something of its own for every line, such as a diff's old and new numbers or blame.
@MainActor
protocol TextViewerSideColumn: AnyObject {
    var width: CGFloat { get }
    /// Draws one line's part of the column; `rect` is that line's row in the gutter, the first one where the line wraps.
    func draw(line: Int, in rect: CGRect)
    /// What the pointer finds at `x` of a line's part of the column; nil where the column only shows something.
    func target(line: Int, x: CGFloat) -> TextViewerSideTarget?
}

extension TextViewerSideColumn {
    func target(line: Int, x: CGFloat) -> TextViewerSideTarget? { nil }
}

/// A part of a side column that explains itself under the pointer, such as a block of blamed lines.
struct TextViewerSideTarget {
    /// The lines the part covers and how far it reaches from the column's leading edge; they are washed while the pointer is on them.
    let lines: ClosedRange<Int>
    let width: CGFloat
    let toolTip: String
    /// Nil where a click does nothing.
    let onClick: (() -> Void)?
    let menuItems: () -> [NSMenuItem]
}

/// Diagonal stripes anchored to the document, so they run on unbroken across rows and views that share `phase`.
enum Hatch {
    /// Fills `path` with stripes rising to the right; `phase` is the document's vertical offset of the path's coordinate origin.
    @MainActor
    static func fill(_ path: NSBezierPath, colour: NSColor, phase: CGFloat) {
        guard let context = NSGraphicsContext.current else { return }
        context.saveGraphicsState()
        path.addClip()
        let bounds = path.bounds
        let spacing = Theme.TextViewer.hatchSpacing
        let stripes = NSBezierPath()
        stripes.lineWidth = Theme.TextViewer.hatchStroke
        // Stripes are the lines x + y = k with k on the grid of `spacing`, measured in document coordinates.
        let first = floor((bounds.minX + bounds.minY + phase) / spacing) * spacing - phase
        var k = first
        while k <= bounds.maxX + bounds.maxY {
            stripes.move(to: NSPoint(x: k - bounds.maxY, y: bounds.maxY))
            stripes.line(to: NSPoint(x: k - bounds.minY, y: bounds.minY))
            k += spacing
        }
        colour.setStroke()
        stripes.stroke()
        context.restoreGraphicsState()
    }
}
