import AppKit
import GitBonsaiCore
import Hosting

/// Where the ref pills of one history row go and how one pill looks; shared by the row and its expansion.
@MainActor
enum RefPills {
    private typealias P = Theme.Pill

    struct Placement {
        let index: Int
        let rect: CGRect
        let textWidth: CGFloat
        let isTruncated: Bool
    }

    /// The pills that fit into the label column, right-aligned toward the graph, with a "+n" counter for the rest.
    struct CompactLayout {
        var placements: [Placement] = []
        var counter: (text: NSAttributedString, rect: CGRect)?
        /// Right edge of the pills, where the connector to the node starts; nil when none fits.
        var end: CGFloat?

        /// Something of the row's refs is not readable here: a label left out or a name cut short.
        var hidesSomething: Bool { counter != nil || placements.contains(where: \.isTruncated) }
    }

    /// What lies under `point` in a row's pills: the rounded shape of a pill, cut short or not, or the "+n" counter with a little slack around it.
    enum Hit: Equatable {
        case pill(Int)
        case counter
    }

    static func hit(_ layout: CompactLayout, at point: CGPoint) -> Hit? {
        if let placement = hit(layout.placements, at: point) { return .pill(placement.index) }
        if let counter = layout.counter {
            let inset = Theme.RefOverlay.counterHitInset
            if counter.rect.insetBy(dx: -inset, dy: -inset).contains(point) { return .counter }
        }
        return nil
    }

    static func hit(_ placements: [Placement], at point: CGPoint) -> Placement? {
        placements.first { shape(of: $0.rect).contains(point) }
    }

    /// The capsule a pill fills, inset by half its border.
    private static func shape(of rect: CGRect) -> CGPath {
        let edge = P.stroke / 2
        return CGPath(roundedRect: rect.insetBy(dx: edge, dy: edge), cornerWidth: P.height / 2 - edge, cornerHeight: P.height / 2 - edge, transform: nil)
    }

    private static func title(_ pill: PillModel) -> NSAttributedString {
        NSAttributedString(string: pill.name, attributes: [.font: pill.isHead ? P.fontStrong : P.font, .foregroundColor: Theme.ink, .paragraphStyle: untightened])
    }

    /// Cut with "…" at the same letter spacing: AppKit's default tightens a line before cutting it, so a name cut short in the row would look smaller than the same name expanded on hover.
    private static let untightened: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.allowsDefaultTighteningForTruncation = false
        return style
    }()

    /// Width of everything but the name: padding, the ref's glyphs before it, a pull request's glyph and the remotes' owners after it.
    static func chrome(_ pill: PillModel) -> CGFloat {
        leading(pill) + trailing(pill)
    }

    /// From the pill's left edge to its name.
    private static func leading(_ pill: PillModel) -> CGFloat {
        let glyphs = CGFloat(pill.glyphs.count)
        guard glyphs > 0 else { return P.padding + P.textGap }
        return P.padding + glyphs * P.glyph + (glyphs - 1) * P.glyphGap + P.glyphTextGap + P.textGap
    }

    /// From the end of the name to the pill's right edge; a pull request's glyph and the remotes' owners sit at the end so the name stays where it was before they loaded.
    private static func trailing(_ pill: PillModel) -> CGFloat {
        let pullRequest = pill.pullRequest == nil ? 0 : P.glyphTextGap + P.glyph
        guard !pill.remotes.isEmpty else { return pill.pullRequest == nil ? P.trailingPadding : pullRequest + P.padding }
        return pullRequest + P.glyphTextGap + avatarsWidth(pill)
    }

    /// The owner pictures side by side, each overlapping the next.
    private static func avatarsWidth(_ pill: PillModel) -> CGFloat {
        pill.remotes.isEmpty ? 0 : P.avatar + CGFloat(pill.remotes.count - 1) * P.avatarStep
    }

    /// The capsule's part of `rect`: it ends under the centre of the last owner picture, which reaches beyond it.
    private static func capsule(of rect: CGRect, _ pill: PillModel) -> CGRect {
        pill.remotes.isEmpty ? rect : CGRect(x: rect.minX, y: rect.minY, width: rect.width - P.avatar / 2, height: rect.height)
    }

    /// Width of the pill with its whole name.
    static func naturalWidth(_ pill: PillModel) -> CGFloat {
        chrome(pill) + ceil(title(pill).size().width)
    }

    /// The second line a pill with a pull request shows when it expands on hover: number and title.
    private static func pullRequestLine(_ pill: PillModel) -> NSAttributedString? {
        guard let pullRequest = pill.pullRequest else { return nil }
        return NSAttributedString(string: "\(pullRequest.reference) \(pullRequest.title)", attributes: [.font: P.font, .foregroundColor: Theme.inkMuted, .paragraphStyle: untightened])
    }

    /// Size of the expanded pill: whole name, and below it the pull request's line when there is one.
    static func expandedSize(_ pill: PillModel) -> CGSize {
        guard let line = pullRequestLine(pill) else { return CGSize(width: naturalWidth(pill), height: P.height) }
        let lineWidth = ceil(line.size().width)
        let lineEnd = pill.remotes.isEmpty ? P.trailingPadding : P.trailingPadding + P.avatar / 2
        return CGSize(width: max(naturalWidth(pill), P.padding + P.textGap + lineWidth + lineEnd), height: P.height + P.secondLine)
    }

    /// Measures only the pills that are drawn, so a row with many refs costs no more than one with a few.
    static func compactLayout(_ pills: [PillModel], label: ClosedRange<CGFloat>, midY: CGFloat) -> CompactLayout {
        var layout = CompactLayout()
        guard !pills.isEmpty else { return layout }
        let rightEdge = label.upperBound - P.trailing
        var right = rightEdge
        for (index, pill) in pills.enumerated() {
            let remaining = pills.count - index
            let reserve = remaining > 1 ? P.counterReserve : 0
            let available = right - label.lowerBound - P.padding - reserve
            let chrome = chrome(pill)
            guard available - chrome > P.minimumText else { break }
            let fullWidth = title(pill).size().width
            let textWidth = min(fullWidth, available - chrome)
            let rect = CGRect(x: right - chrome - textWidth, y: midY - P.height / 2, width: chrome + textWidth, height: P.height)
            layout.placements.append(Placement(index: index, rect: rect, textWidth: textWidth, isTruncated: textWidth < fullWidth))
            right = rect.minX - P.spacing
        }
        if layout.placements.count < pills.count {
            let text = NSAttributedString(string: "+\(pills.count - layout.placements.count)", attributes: [.font: P.font, .foregroundColor: Theme.inkMuted])
            let size = text.size()
            layout.counter = (text, CGRect(x: right - size.width, y: midY - size.height / 2, width: size.width, height: size.height))
        }
        layout.end = layout.placements.isEmpty ? nil : rightEdge
        return layout
    }

    /// Draws one pill into `rect` (flipped coordinates); the name gets `textWidth` and is cut with "…" beyond it. `title` replaces the plain name, such as with search hits highlighted.
    static func draw(_ pill: PillModel, in rect: CGRect, textWidth: CGFloat, strand: NSColor, context: CGContext, title: NSAttributedString? = nil) {
        let midY = rect.minY + P.height / 2
        let capsule = capsule(of: rect, pill)
        let path = shape(of: capsule)
        // The pill draws into a layer of its own, so the owners' rings can clear it and let the row's ground show through.
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        defer { context.endTransparencyLayer() }
        // The ground is opaque (strand mixed into the surface) so the connector never shows through.
        let ground = strand.mixed(into: Theme.surface0, fraction: pill.isHead ? P.tint.head : P.tint.plain)
        context.setFillColor(ground.cgColor)
        context.addPath(path)
        context.fillPath()
        if P.stroke > 0 {
            context.setStrokeColor(strand.withAlphaComponent(pill.isHead ? P.border.head : P.border.plain).cgColor)
            context.setLineWidth(P.stroke)
            context.addPath(path)
            context.strokePath()
        }
        var x = rect.minX + P.padding
        for glyph in pill.glyphs {
            glyph.draw(in: CGRect(x: x, y: midY - P.glyph / 2, width: P.glyph, height: P.glyph), tint: Theme.ink, context: context)
            x += P.glyph + P.glyphGap
        }
        let title = title ?? Self.title(pill)
        let textRect = CGRect(x: rect.minX + leading(pill), y: midY - title.size().height / 2, width: textWidth, height: title.size().height)
        title.draw(with: textRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        if let pullRequest = pill.pullRequest {
            let glyphX = textRect.minX + min(textWidth, ceil(title.size().width)) + P.glyphTextGap
            pullRequest.state.drawGlyph(in: CGRect(x: glyphX, y: midY - P.glyph / 2, width: P.glyph, height: P.glyph), ground: ground, context: context)
        }
        // The first remote's owner lies on top; each ring clears the pill and the picture below it.
        for (index, owner) in pill.remotes.enumerated().reversed() {
            let x = rect.maxX - P.avatar - CGFloat(pill.remotes.count - 1 - index) * P.avatarStep
            let disc = CGRect(x: x, y: midY - P.avatar / 2, width: P.avatar, height: P.avatar)
            context.setBlendMode(.clear)
            context.fillEllipse(in: disc)
            context.setBlendMode(.normal)
            owner.draw(in: disc.insetBy(dx: P.avatarRing, dy: P.avatarRing), font: P.avatarFont, context: context)
        }
        guard rect.height > P.height, let line = pullRequestLine(pill) else { return }
        let lineSize = line.size()
        // From the pill's left edge, under the glyphs, and centred as far from the bottom as the name is from the top.
        let left = rect.minX + P.padding + P.textGap
        line.draw(with: CGRect(x: left, y: rect.maxY - P.height / 2 - lineSize.height / 2, width: capsule.maxX - P.trailingPadding - left, height: lineSize.height), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}
