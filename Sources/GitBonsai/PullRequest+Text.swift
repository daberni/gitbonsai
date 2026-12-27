import AppKit
import Hosting

/// How the app shows a pull request's state: its word, its glyph and colour for where it stands (open, draft, merged, closed), and a mark for what holds an open one up.
extension PullRequest.State {
    var title: String {
        switch self {
        case .draft: String(localized: "pullRequest.state.draft", defaultValue: "Draft", bundle: .module, comment: "State of a pull request.")
        case .open: String(localized: "pullRequest.state.open", defaultValue: "Open", bundle: .module, comment: "State of a pull request.")
        case .checksPending: String(localized: "pullRequest.state.checksPending", defaultValue: "Checks running", bundle: .module, comment: "State of an open pull request whose checks have not finished.")
        case .checksFailed: String(localized: "pullRequest.state.checksFailed", defaultValue: "Checks failed", bundle: .module, comment: "State of an open pull request with failing checks.")
        case .conflicts: String(localized: "pullRequest.state.conflicts", defaultValue: "Conflicts", bundle: .module, comment: "State of an open pull request that conflicts with its base branch.")
        case .merged: String(localized: "pullRequest.state.merged", defaultValue: "Merged", bundle: .module, comment: "State of a pull request.")
        case .closed: String(localized: "pullRequest.state.closed", defaultValue: "Closed", bundle: .module, comment: "State of a pull request closed without merging.")
        }
    }

    var glyph: NSImage {
        switch self {
        case .draft: .pullRequestDraft
        case .merged: .pullRequestMerged
        case .closed: .pullRequestClosed
        case .open, .checksPending, .checksFailed, .conflicts: .pullRequestOpen
        }
    }

    /// The glyph's colour: where the pull request stands, as GitHub colours it.
    @MainActor var color: NSColor {
        switch self {
        case .draft: Theme.PullRequest.draft
        case .merged: Theme.PullRequest.merged
        case .closed: Theme.PullRequest.closed
        case .open, .checksPending, .checksFailed, .conflicts: Theme.PullRequest.open
        }
    }

    /// The colour of the dot on the glyph and of the state's word: what holds an open pull request up; nil when nothing does.
    @MainActor var attention: NSColor? {
        switch self {
        case .checksFailed: Theme.PullRequest.checksFailed
        case .checksPending: Theme.PullRequest.checksPending
        case .conflicts: Theme.PullRequest.conflicts
        case .open, .draft, .merged, .closed: nil
        }
    }

    /// Draws the glyph with its dot into `rect`; `ground` rings the dot so it stands off the glyph.
    @MainActor func drawGlyph(in rect: CGRect, ground: NSColor, context: CGContext) {
        glyph.draw(in: rect, tint: color, context: context)
        guard let attention else { return }
        let size = rect.width * Theme.PullRequest.badge
        let dot = CGRect(x: rect.maxX - size, y: rect.maxY - size, width: size, height: size)
        context.setFillColor(attention.cgColor)
        context.setStrokeColor(ground.cgColor)
        context.setLineWidth(Theme.PullRequest.badgeRing)
        context.addEllipse(in: dot)
        context.drawPath(using: .fillStroke)
    }

    /// The glyph with its dot as an image, for views that show it beside text; `gap` is empty room after it, for buttons that set no space between image and title.
    @MainActor func image(size: CGFloat, ground: NSColor, gap: CGFloat = 0) -> NSImage {
        NSImage(size: NSSize(width: size + gap, height: size), flipped: true) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            MainActor.assumeIsolated { drawGlyph(in: CGRect(x: 0, y: 0, width: size, height: size), ground: ground, context: context) }
            return true
        }
    }
}

extension PullRequest {
    /// "#123" without the digit grouping a number in localized text gets.
    var reference: String { "#\(String(number))" }
}
