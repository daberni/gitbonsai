import AppKit

/// Component tokens of pull requests in the history, sidebar and detail panel. The states keep GitHub's hues, so they read as on the web, taken from the app's own palette where it has one.
@MainActor
extension Theme {
    @MainActor enum PullRequest {
        static let open = Theme.moss
        static let draft = Theme.inkMuted
        /// GitHub's violet, muted towards the palette's earthy tones.
        static let merged = dynamic(0x7a62a8, 0xa592cc)
        static let closed = Theme.persimmon
        static let checksFailed = Theme.persimmon
        static let checksPending = Theme.ochre
        static let conflicts = Theme.clay

        /// The dot on the glyph for failed or running checks and conflicts, as a share of the glyph's box, with a ring in the pill's ground around it.
        static let badge: CGFloat = 0.42
        static let badgeRing = Stroke.icon

        /// The pull request's button under the people in the detail panel.
        enum Button {
            /// Between two buttons when a commit has several pull requests.
            static let spacing = Space.s
            static let glyph = Icon.regular
        }
    }
}
