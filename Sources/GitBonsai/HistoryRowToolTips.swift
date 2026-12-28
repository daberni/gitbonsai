import GitBonsaiCore
import AppKit
import GitEngine

/// The tooltips of history rows, one per cell rather than one for the whole row: the exact date over the date column, the working directory's hint over its counts,
/// the full text of a subject or author only where the row cuts it off, and the pull request of a pill that has one. Cut-off ref pills need no other; hovering them expands them in place.
/// The widths follow the same column layout and fonts `GraphRowView` draws with.
@MainActor
final class HistoryRowToolTips {
    private struct Tip: Equatable {
        let range: ClosedRange<CGFloat>
        let text: String
    }

    private var regions: [ObjectIdentifier: ToolTipRegions] = [:]

    /// Replaces the view's tooltips with those of the model at the given row width.
    func install(on view: NSView, model: GraphRowContent, width: CGFloat) {
        let tips = Self.tips(for: model, width: width)
        let key = ObjectIdentifier(view)
        let viewRegions = regions[key] ?? ToolTipRegions()
        viewRegions.set(tips.map { ToolTipRegions.Region(rect: NSRect(x: $0.range.lowerBound, y: 0, width: $0.range.upperBound - $0.range.lowerBound, height: Theme.Graph.rowHeight), text: $0.text) }, on: view)
        regions[key] = viewRegions
    }

    private static func tips(for model: GraphRowContent, width: CGFloat) -> [Tip] {
        typealias C = Theme.Cell
        let layout = model.columns.layout(in: width)
        var tips: [Tip] = []
        if model.wipCounts != nil {
            return [Tip(range: layout.commit, text: String(localized: "history.row.uncommittedChanges", defaultValue: "Uncommitted changes", bundle: .module))]
        }
        let textX = layout.commit.lowerBound + C.subjectLeading
        let subjectWidth = max(layout.commit.upperBound - textX - C.leading, C.minimumSubject)
        var font = model.isHead ? Theme.bodyStrong : Theme.body
        if model.kind == .stash { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
        if Self.width(of: model.subject, font: font) > subjectWidth {
            tips.append(Tip(range: textX...(textX + subjectWidth), text: model.subject))
        }
        func cutOff(_ text: String, in range: ClosedRange<CGFloat>?, font: NSFont) {
            guard let range else { return }
            let available = range.upperBound - range.lowerBound - C.leading - C.trailing
            guard available > C.minimumText, Self.width(of: text, font: font) > available else { return }
            tips.append(Tip(range: range, text: text))
        }
        cutOff(model.commit.authorName, in: layout.author, font: Theme.caption)
        if let date = layout.date {
            tips.append(Tip(range: date, text: DateText.exact(model.commit.authorDate)))
        }
        return tips
    }

    private static func width(of text: String, font: NSFont) -> CGFloat {
        NSAttributedString(string: text, attributes: [.font: font]).size().width
    }
}
