import AppKit

/// One line with a file's path. In a narrow field the folder gives way from the front; a name that does not fit even alone is shortened in the middle, so its start and its extension stay.
final class FilePathField: NSTextField {
    override class var cellClass: AnyClass? {
        get { FilePathCell.self }
        set {}
    }

    /// The room the name needs without its folder.
    var nameWidth: CGFloat { pathCell?.name.cellSize.width ?? 0 }
    private var pathCell: FilePathCell? { cell as? FilePathCell }

    init() {
        super.init(frame: .zero)
        isEditable = false
        isSelectable = false
        isBezeled = false
        drawsBackground = false
        usesSingleLineMode = true
        maximumNumberOfLines = 1
        cell?.wraps = false
        lineBreakMode = .byTruncatingHead
    }

    required init?(coder: NSCoder) { nil }

    /// `path` ends with `name`; for a rename the old path stands before the new one.
    func show(path: String, name: String) {
        func text(_ string: String, font: NSFont, color: NSColor, truncating: NSLineBreakMode) -> NSAttributedString {
            let paragraph = NSMutableParagraphStyle()
            paragraph.lineBreakMode = truncating
            return NSAttributedString(string: string, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph])
        }
        let whole = NSMutableAttributedString(attributedString: text(String(path.dropLast(name.count)), font: Theme.body, color: Theme.inkMuted, truncating: .byTruncatingHead))
        whole.append(text(name, font: Theme.bodyStrong, color: Theme.ink, truncating: .byTruncatingHead))
        attributedStringValue = whole
        pathCell?.name.attributedStringValue = text(name, font: Theme.bodyStrong, color: Theme.ink, truncating: .byTruncatingMiddle)
        needsDisplay = true
    }
}

private final class FilePathCell: NSTextFieldCell {
    let name: NSTextFieldCell = {
        let cell = NSTextFieldCell(textCell: "")
        cell.usesSingleLineMode = true
        cell.wraps = false
        cell.lineBreakMode = .byTruncatingMiddle
        return cell
    }()

    override func drawInterior(withFrame cellFrame: NSRect, in controlView: NSView) {
        let ellipsis = NSAttributedString(string: "…", attributes: [.font: Theme.bodyStrong]).size().width
        let fits = cellSize.width <= cellFrame.width || name.cellSize.width + ellipsis <= cellFrame.width
        if fits { super.drawInterior(withFrame: cellFrame, in: controlView) } else { name.drawInterior(withFrame: cellFrame, in: controlView) }
    }
}
