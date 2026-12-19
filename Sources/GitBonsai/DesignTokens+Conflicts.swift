import GitBonsaiCore
import AppKit

/// Component tokens of the conflict view in the history pane.
@MainActor
extension Theme {
    enum Conflict {
        static let headerHeight = Diff.headerHeight
        /// Around the card of a conflict without lines, such as delete/modify or binary.
        static let padding = Space.l
        static let cardPadding = Space.m
        static let cardRadius = Radius.md
        static let cardGap = Space.s
        /// The captions above the three columns.
        static let captionHeight = Window.columnHeader
        static let captionInset = Space.m
        /// The strip between two columns of the merge window, with the bands from a side to the result and the buttons beside each side.
        static let connectorWidth: CGFloat = 76
        /// A take, add or untake button: the whole square reacts, the symbol sits in its middle.
        static let actionSize: CGFloat = 28
        static let actionSymbol = Icon.regular
        static let actionRadius = Radius.sm
        /// The button's fill at rest and under the pointer, over the band.
        static let actionRest: CGFloat = 0.14
        static let actionHover: CGFloat = 0.28
        /// Where the button sits from the column's edge.
        static let actionInset = Space.xs
        /// A connector band of a side already in the result is washed quieter.
        static let takenTint: CGFloat = 0.06
        /// The line washes of a change in the result, and the stronger gutter wash beside them.
        static let lineTint: CGFloat = 0.14
        static let gutterTint: CGFloat = 0.24
        /// The stripes over an open conflict, in the result and on its connector band.
        static let hatchTint: CGFloat = 0.22
        /// The wash over base lines in the result where a change not yet applied would land.
        static let pendingTint: CGFloat = 0.07
        /// The band on the connector and its edges.
        static let connectorTint: CGFloat = 0.18
        static let connectorEdge: CGFloat = 0.55
        /// The change the navigation stands on gets a stronger edge.
        static let currentEdge = Stroke.strand
        /// A change's band behind its lines, the lighter part where a side has no line, and the hairlines at its edges.
        static let bandTint: CGFloat = 0.16
        static let paddingTint: CGFloat = 0.07
        static let bandEdgeAlpha: CGFloat = 0.45
        /// A change without lines on any side still shows as a thin band.
        static let emptyBand: CGFloat = 3
        /// The bar at the left edge of the change the keyboard navigation stands on.
        static let currentStroke = Stroke.strand + 1
        static let currentAlpha: CGFloat = 0.7
        /// The result column of the merge window stands apart as the one to type into: a faint neutral wash over its backdrop, since every hue carries a meaning here, its caret's line marked; the read-only sides are dimmed.
        static let resultTint: CGFloat = 0.05
        static let caretLineTint: CGFloat = 0.06
        static let sideDim: CGFloat = 0.82
        /// Space left and right of a line number.
        static let numberPadding = Space.s
        /// The width the file name keeps in the header before the optional elements give way.
        static let minimumTitle: CGFloat = 180
        /// The merge window when it first opens, and its smallest size.
        static let windowSize = NSSize(width: 1280, height: 820)
        static let windowMinimumSize = NSSize(width: 820, height: 420)
    }
}
