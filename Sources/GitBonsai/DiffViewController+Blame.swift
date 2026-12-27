import GitBonsaiCore
import AppKit
import GitEngine
import TextViewerModel

/// Whether the whole file shows who last changed each line, what git answered, and what a click or the context menu on it does.
@MainActor
final class DiffBlame {
    var isOn = false
    private(set) var shown: Blame?
    private(set) var failure: String?
    /// A click on lines of another commit, with the clicked line's number in that commit.
    var onSelect: ((Blame.Origin, _ line: Int) -> Void)?
    var menuItems: ((Blame.Origin) -> [NSMenuItem])?

    var isMissing: Bool { shown == nil && failure == nil }

    func clear() {
        shown = nil
        failure = nil
    }

    func take(_ result: Result<Blame, any Error>) {
        clear()
        switch result {
        case .success(let blame): shown = blame
        case .failure(let error): failure = DiffViewController.message(of: error)
        }
    }
}

/// The "Blame" mode of the history window: the file as the shown version left it, without its changes, and beside each line who last changed it.
extension DiffViewController {
    /// Blame shows a text that exists in the version shown.
    var showsBlame: Bool {
        guard blame.isOn, mode == .file, images == nil || imageMode == .text, let diff else { return false }
        return !diff.isBinary && !diff.isDeleted
    }

    /// The lines come from the read of the whole file, so they show before git has found who made them.
    func showBlame() {
        guard let selection, !blame.isOn else { return }
        blame.isOn = true
        if mode == .file { model.retry() } else { model.setMode(.file, of: selection, isChoice: false) }
    }

    func blameContent() -> TextViewer.Content {
        let lines = fileLines.filter { $0.kind != .removed }
        let document = TextDocument(lines: lines.map(\.text), carriageReturns: lines.count(where: \.carriageReturn))
        let commit: ObjectName? = if case .commit(let commit, _) = selection?.source { commit.id } else { nil }
        return TextViewer.Content(document: document, language: selection.flatMap { SyntaxLanguage(path: $0.path) }, decorations: [:], sideColumn: BlameSideColumn(blame: blame, commit: commit))
    }

    func applyBlame(_ result: Result<Blame, any Error>, of selection: FileSelection) {
        guard self.selection == selection, showsBlame else { return }
        blame.take(result)
        if pane == .file {
            showFileNotice()
            fileViewer.gutter.contentReplaced()
        } else if let failure = blame.failure {
            showContent(insteadOfLines: Self.failureContent(failure, title: String(localized: "diff.failed.blameTitle", defaultValue: "The blame could not be read", bundle: .module)), scrolling: .keep)
        } else if let lines = blame.shown?.lines, !lines.isEmpty {
            // git's diff of a file that was only renamed has no lines; the blame has them all.
            fileLines = lines.enumerated().map { DiffLine(kind: .context, text: $1.text, oldNumber: $0 + 1, newNumber: $0 + 1, carriageReturn: $1.carriageReturn) }
            showContent(insteadOfLines: nil, scrolling: .start(sideways: true))
        }
    }

    /// Scrolls the blamed file to a line, with a few lines above it.
    func reveal(line number: Int) {
        guard pane == .file, showsBlame else { return }
        fileViewer.scrollToTop(line: max(number - 1 - Theme.Blame.linesAbove, 0), resettingSideways: false)
    }
}

/// Author, date and commit in front of the line numbers, once for each run of lines from the same commit. The room is there from the start, so the text stays in place when git answers.
@MainActor
final class BlameSideColumn: TextViewerSideColumn {
    private typealias B = Theme.Blame

    /// A run of lines one commit changed last.
    private struct Block {
        let lines: ClosedRange<Int>
        let origin: Int
    }

    private let blame: DiffBlame
    /// The commit the lines belong to; its own lines lead nowhere else.
    private let commit: ObjectName?
    /// The blocks of git's answer, in the order of the lines.
    private var blocks: [Block]?

    init(blame: DiffBlame, commit: ObjectName?) {
        self.blame = blame
        self.commit = commit
    }

    var width: CGFloat { B.columnWidth + Theme.Diff.numberColumn }

    func draw(line index: Int, in rect: CGRect) {
        let number = NSAttributedString(string: "\(index + 1)", attributes: [.font: Theme.mono, .foregroundColor: Theme.inkFaint])
        let size = number.size()
        number.draw(at: CGPoint(x: rect.minX + width - Theme.Diff.textInset - size.width, y: rect.minY + (rect.height - size.height) / 2))
        guard let blame = blame.shown, let block = block(at: index), block.lines.lowerBound == index else { return }
        if index > 0 {
            Theme.hairline.setFill()
            CGRect(x: rect.minX, y: rect.minY, width: B.columnWidth, height: Theme.Stroke.hairline).fill()
        }
        let origin = blame.origins[block.origin]
        let room = CGRect(x: rect.minX + Theme.Space.s, y: rect.minY, width: B.columnWidth - 2 * Theme.Space.s, height: rect.height)
        guard let commit = origin.commit else {
            draw(String(localized: "diff.blame.uncommitted", defaultValue: "Uncommitted", bundle: .module, comment: "In the blame column beside lines that are not committed yet"), font: Theme.caption, color: Theme.inkFaint, in: room)
            return
        }
        let (sha, rest) = room.divided(atDistance: B.shaWidth, from: .maxXEdge)
        let (date, author) = rest.divided(atDistance: B.dateWidth, from: .maxXEdge)
        draw(origin.authorName, font: Theme.caption, color: Theme.ink, in: author)
        draw(DateText.day(origin.authorDate), font: Theme.captionDigits, color: Theme.inkMuted, in: date)
        draw(commit.short, font: Theme.monoSmall, color: Theme.inkFaint, in: sha)
    }

    func target(line index: Int, x: CGFloat) -> TextViewerSideTarget? {
        guard x < B.columnWidth, let answer = blame.shown, let block = block(at: index) else { return nil }
        let origin = answer.origins[block.origin]
        guard let commit = origin.commit else { return nil }
        let toolTip = [origin.subject, "\(origin.authorName) · \(DateText.exact(origin.authorDate))", commit.rawValue].joined(separator: "\n")
        let line = answer.lines[index].originalNumber
        return TextViewerSideTarget(lines: block.lines, width: B.columnWidth, toolTip: toolTip, onClick: commit == self.commit ? nil : { [blame] in blame.onSelect?(origin, line) }, menuItems: { [blame] in blame.menuItems?(origin) ?? [] })
    }

    private func block(at index: Int) -> Block? {
        guard let blame = blame.shown, blame.lines.indices.contains(index) else { return nil }
        let blocks = blocks ?? Self.blocks(of: blame.lines)
        self.blocks = blocks
        // The last block that starts at or before the line.
        var (low, high) = (0, blocks.count)
        while low < high {
            let middle = (low + high) / 2
            if blocks[middle].lines.lowerBound <= index { low = middle + 1 } else { high = middle }
        }
        return low > 0 && blocks[low - 1].lines.contains(index) ? blocks[low - 1] : nil
    }

    private static func blocks(of lines: [Blame.Line]) -> [Block] {
        var blocks: [Block] = []
        for (index, line) in lines.enumerated() {
            let origin = line.origin
            if let last = blocks.last, last.origin == origin {
                blocks[blocks.count - 1] = Block(lines: last.lines.lowerBound...index, origin: origin)
            } else {
                blocks.append(Block(lines: index...index, origin: origin))
            }
        }
        return blocks
    }

    private func draw(_ text: String, font: NSFont, color: NSColor, in rect: CGRect) {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingTail
        let label = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph])
        let height = ceil(label.size().height)
        label.draw(with: CGRect(x: rect.minX, y: rect.midY - height / 2, width: rect.width - Theme.Space.xs, height: height), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}
