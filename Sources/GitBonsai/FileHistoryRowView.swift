import GitBonsaiCore
import AppKit
import GitEngine

/// One entry of a file's history, drawn: what happened to the file and the subject, below them author, age and short SHA, and for a commit that renamed the file both names.
final class FileHistoryRowView: NSView {
    private typealias F = Theme.FileHistory
    static let identifier = NSUserInterfaceItemIdentifier("FileHistoryRowView")

    var entry: FileHistoryModel.Entry? {
        didSet {
            toolTip = entry.map(Self.toolTip)
            setAccessibilityLabel(entry.map(Self.title))
            needsDisplay = true
        }
    }

    init() {
        super.init(frame: .zero)
        identifier = Self.identifier
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    static func height(of entry: FileHistoryModel.Entry) -> CGFloat {
        2 * F.rowPadding + CGFloat(entry.file.originalPath == nil ? 2 : 3) * F.lineStep
    }

    private static func title(_ entry: FileHistoryModel.Entry) -> String {
        switch entry {
        case .uncommitted: String(localized: "history.row.uncommittedChanges", defaultValue: "Uncommitted changes", bundle: .module)
        case .commit(let revision): revision.commit.subject
        }
    }

    private static func toolTip(_ entry: FileHistoryModel.Entry) -> String {
        let commit: [String] = if case .commit(let revision) = entry { ["\(revision.commit.authorName) · \(DateText.exact(revision.commit.authorDate))", revision.id.rawValue] } else { [] }
        let path = entry.file.originalPath.map { "\($0) → \(entry.file.path)" } ?? entry.file.path
        return ([title(entry)] + commit + [path]).joined(separator: "\n")
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let entry else { return }
        let left = F.rowPadding
        let textLeft = left + F.letterWidth
        let right = bounds.width - F.rowPadding
        var line = CGRect(x: textLeft, y: F.rowPadding, width: right - textLeft, height: F.lineStep)
        draw(String(entry.file.state.rawValue), font: Theme.monoStrong, color: entry.file.state.tint, in: CGRect(x: left, y: line.minY, width: F.letterWidth, height: line.height))
        draw(Self.title(entry), font: Theme.bodyMedium, color: Theme.ink, in: line)
        line.origin.y += F.lineStep
        switch entry {
        case .uncommitted:
            draw(String(localized: "common.workingDirectory", defaultValue: "Working Directory", bundle: .module), font: Theme.caption, color: Theme.inkMuted, in: line)
        case .commit(let revision):
            let sha = NSAttributedString(string: revision.commit.shortID, attributes: [.font: Theme.monoSmall, .foregroundColor: Theme.inkFaint])
            let shaWidth = ceil(sha.size().width)
            sha.draw(at: CGPoint(x: right - shaWidth, y: line.midY - sha.size().height / 2))
            draw("\(revision.commit.authorName) · \(DateText.shortRelative(revision.commit.authorDate))", font: Theme.caption, color: Theme.inkMuted, in: CGRect(x: line.minX, y: line.minY, width: line.width - shaWidth - Theme.Space.s, height: line.height))
        }
        guard let old = entry.file.originalPath else { return }
        line.origin.y += F.lineStep
        draw(RenamedPath.text(old: old, new: entry.file.path), font: Theme.caption, color: Theme.inkMuted, in: line, cut: .byTruncatingMiddle)
    }

    private func draw(_ text: String, font: NSFont, color: NSColor, in rect: CGRect, cut: NSLineBreakMode = .byTruncatingTail) {
        guard rect.width > 0 else { return }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = cut
        let label = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
        let height = ceil(label.size().height)
        label.draw(in: CGRect(x: rect.minX, y: rect.midY - height / 2, width: rect.width, height: height))
    }
}
