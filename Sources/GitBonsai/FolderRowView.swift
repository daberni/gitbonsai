import AppKit

/// One folder of the file tree: folder glyph and name, and on the right the number of changed files in it, nested ones included.
/// Hovered, it shows the buttons all its files share, which act on all of them; the file list handles clicks, keys and menus, the outline view the indent and the disclosure triangle.
final class FolderRowView: NSTableCellView, FileListRow {
    struct Model: Equatable {
        /// Relative to the folder above; joined names for folders that only hold one folder.
        let name: String
        let count: Int
        var actions: [FileRowView.Action]
    }

    private typealias M = Theme.FileList
    var model: Model {
        didSet {
            if model != oldValue { needsDisplay = true }
        }
    }
    var isSelected = false { didSet { if isSelected != oldValue { needsDisplay = true } } }
    private var hover: FileRowView.Hover? { didSet { if hover != oldValue { needsDisplay = true } } }

    init(model: Model) {
        self.model = model
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { true }

    override func prepareForReuse() {
        super.prepareForReuse()
        hover = nil
    }

    func setHover(_ hover: FileRowView.Hover?) { self.hover = hover }

    func action(at point: CGPoint) -> FileRowView.Action? {
        model.actions.indices.first { FileRowView.actionRect($0, in: bounds).contains(point) }.map { model.actions[$0] }
    }

    override func draw(_ dirtyRect: NSRect) {
        if isSelected || hover != nil {
            (isSelected ? Theme.surfaceSelected : Theme.Window.panelRowHover).setFill()
            NSBezierPath(roundedRect: bounds, xRadius: M.rowRadius, yRadius: M.rowRadius).fill()
        }
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let midY = bounds.midY
        let glyph = Theme.Icon.small
        // In the letter column of a file row, so the name lines up with the file names one level down.
        let folderRect = CGRect(x: Theme.Space.xs, y: midY - glyph / 2, width: glyph, height: glyph)
        NSImage.folder.draw(in: folderRect, tint: Theme.inkMuted, context: context)

        let trailingWidth: CGFloat
        if hover != nil && !model.actions.isEmpty {
            FileRowView.drawActions(model.actions, hovered: hover?.action, in: bounds)
            trailingWidth = bounds.maxX - Theme.Space.xs - FileRowView.actionRect(model.actions.count - 1, in: bounds).minX
        } else {
            let count = NSAttributedString(string: model.count.formatted(.number.locale(AppLanguage.locale)), attributes: [.font: Theme.captionDigits, .foregroundColor: Theme.inkMuted])
            let size = count.size()
            count.draw(at: CGPoint(x: bounds.maxX - Theme.Space.xs - size.width, y: midY - size.height / 2))
            trailingWidth = max(size.width, model.actions.isEmpty ? 0 : bounds.maxX - Theme.Space.xs - FileRowView.actionRect(model.actions.count - 1, in: bounds).minX)
        }

        let nameX = Theme.Space.xs + M.letterWidth
        let available = bounds.maxX - Theme.Space.xs - trailingWidth - M.statGap - nameX
        guard available > 0 else { return }
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineBreakMode = .byTruncatingHead
        let name = NSAttributedString(string: model.name, attributes: [.font: Theme.mono, .foregroundColor: Theme.ink, .paragraphStyle: paragraph])
        let height = name.size().height
        name.draw(with: CGRect(x: nameX, y: midY - height / 2, width: available, height: height), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}
