import GitBonsaiCore
import AppKit
import GitEngine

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
        case .failure(let error): failure = DiffFile.text(of: error)
        }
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
    /// The line of the text the file starts with, below any notices.
    private let firstLine: Int
    /// The commit the lines belong to; its own lines lead nowhere else.
    private let commit: ObjectName?
    /// The blocks of git's answer, in the order of the lines.
    private var blocks: [Block]?

    init(file: DiffFile, firstLine: Int) {
        blame = file.blame
        self.firstLine = firstLine
        commit = if case .commit(let commit, _) = file.selection.source { commit.id } else { nil }
    }

    var width: CGFloat { B.columnWidth + Theme.Diff.numberColumn }

    func draw(line textLine: Int, in rect: CGRect) {
        let index = textLine - firstLine
        guard index >= 0 else { return }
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

    func target(line textLine: Int, x: CGFloat) -> TextViewerSideTarget? {
        let index = textLine - firstLine
        guard x < B.columnWidth, let answer = blame.shown, let block = block(at: index) else { return nil }
        let origin = answer.origins[block.origin]
        guard let commit = origin.commit else { return nil }
        let toolTip = [origin.subject, "\(origin.authorName) · \(DateText.exact(origin.authorDate))", commit.rawValue].joined(separator: "\n")
        let line = answer.lines[index].originalNumber
        return TextViewerSideTarget(lines: (block.lines.lowerBound + firstLine)...(block.lines.upperBound + firstLine), width: B.columnWidth, toolTip: toolTip, onClick: commit == self.commit ? nil : { [blame] in blame.onSelect?(origin, line) }, menuItems: { [blame] in blame.menuItems?(origin) ?? [] })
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
