import AppKit

/// Component tokens of the history window of one file and its blame column.
@MainActor
extension Theme {
    enum FileHistory {
        static let windowSize = NSSize(width: 1280, height: 820)
        static let windowMinimumSize = NSSize(width: 820, height: 420)
        /// The list of commits, left of the diff.
        static let listWidth: CGFloat = 300
        static let listMinimumWidth: CGFloat = 200
        /// The diff keeps this much when the list grows.
        static let diffMinimumWidth: CGFloat = 480
        static let rowPadding = Space.s
        /// From one text line of a row to the next.
        static let lineStep: CGFloat = 18
        /// The status letter in front of the subject.
        static let letterWidth = Space.l
    }

    enum Blame {
        /// Author, date and short SHA of a block.
        static let columnWidth: CGFloat = 248
        static let dateWidth: CGFloat = 72
        static let shaWidth: CGFloat = 60
        /// Lines shown above the one a click leads to.
        static let linesAbove = 5
    }
}
