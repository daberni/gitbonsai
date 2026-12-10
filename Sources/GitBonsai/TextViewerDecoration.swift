import GitBonsaiCore
import AppKit

/// How the caller wants one line to look: washes behind it and in the gutter, marked parts and markers for what is not visible.
struct TextViewerDecoration {
    struct Mark {
        /// UTF-16 columns of the line.
        let columns: Range<Int>
        let tint: NSColor
        /// Only the other side has this text, as in a word diff.
        var struck = false
    }

    var wash: NSColor?
    var gutterWash: NSColor?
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
    /// Draws one line's part of the column; `rect` is that line's row in the gutter.
    func draw(line: Int, in rect: CGRect)
}
