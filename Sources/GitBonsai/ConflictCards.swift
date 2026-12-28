import GitBonsaiCore
import AppKit
import GitEngine
import TextViewerModel

/// How a conflict without hunks is resolved: one whole side, or the file deleted.
enum ConflictFileAction: Equatable {
    case take(ConflictSide)
    case delete
}

/// A binary conflict, or a file both sides deleted: a sentence saying what each side did and the choices, which act at once.
final class ConflictChoiceView: NSView {
    typealias M = Theme.Conflict
    var onAction: ((ConflictFileAction) -> Void)?
    private var buttons: [(ConflictFileAction, PushButton)] = []

    init(conflict: Conflict, sides: ConflictSides) {
        super.init(frame: .zero)
        let sentence = NSTextField(wrappingLabelWithString: "")
        sentence.font = Theme.body
        sentence.textColor = Theme.ink
        sentence.setText(sides.explanation(of: conflict))
        var views: [NSView] = [sentence]
        for action in Self.actions(for: conflict) {
            let button = PushButton(Self.title(of: action, conflict: conflict), role: action == .delete ? .quietDestructive : .standard)
            button.target = self
            button.action = #selector(run(_:))
            buttons.append((action, button))
        }
        let row = NSStackView(views: buttons.map(\.1))
        row.orientation = .horizontal
        row.spacing = Theme.Space.s
        views.append(row)
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = M.cardGap + Theme.Space.xs
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: M.cardPadding),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: M.cardPadding),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -M.cardPadding),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -M.cardPadding),
            sentence.widthAnchor.constraint(equalTo: stack.widthAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }

    /// Binary and too large files offer both sides; a file one side deleted can be kept as the other side has it, or deleted.
    private static func actions(for conflict: Conflict) -> [ConflictFileAction] {
        switch (conflict.stages.ours, conflict.stages.theirs) {
        case (.some, .some): [.take(.ours), .take(.theirs)]
        case (.some, nil): [.take(.ours), .delete]
        case (nil, .some): [.take(.theirs), .delete]
        case (nil, nil): [.delete]
        }
    }

    private static func title(of action: ConflictFileAction, conflict: Conflict) -> String {
        switch (action, conflict.kind) {
        case (.delete, _): String(localized: "conflict.menu.deleteFile", defaultValue: "Delete File", bundle: .module, comment: "Resolves a conflict by deleting the file.")
        case (.take(.ours), .bothModified), (.take(.ours), .bothAdded): String(localized: "conflict.action.useOurs", defaultValue: "Use Ours", bundle: .module, comment: "Resolve a binary conflict with our whole file")
        case (.take(.theirs), .bothModified), (.take(.theirs), .bothAdded): String(localized: "conflict.action.useTheirs", defaultValue: "Use Theirs", bundle: .module, comment: "Resolve a binary conflict with their whole file")
        case (.take, _): String(localized: "conflict.menu.keepFile", defaultValue: "Keep File", bundle: .module, comment: "Resolves a conflict where one side deleted the file by keeping the other side's file.")
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: Theme.Stroke.hairline / 2, dy: Theme.Stroke.hairline / 2), xRadius: M.cardRadius, yRadius: M.cardRadius)
        Theme.surface1.setFill()
        path.fill()
        Theme.hairline.setStroke()
        path.stroke()
    }

    @objc private func run(_ sender: NSButton) {
        guard let action = buttons.first(where: { $0.1 === sender })?.0 else { return }
        onAction?(action)
    }
}

/// A conflicted file with one version to look at, as a diff over the whole file: for a file one side deleted what the other side changed against the base, for a resolved file the result against ours. Without changes the file shows plain. The bar holds the choices.
final class ConflictFileView: NSView {
    private let viewer = TextViewer()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        viewer.translatesAutoresizingMaskIntoConstraints = false
        addSubview(viewer)
        NSLayoutConstraint.activate([
            viewer.topAnchor.constraint(equalTo: topAnchor),
            viewer.leadingAnchor.constraint(equalTo: leadingAnchor),
            viewer.trailingAnchor.constraint(equalTo: trailingAnchor),
            viewer.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    required init?(coder: NSCoder) { nil }

    func wrapLines(_ wraps: Bool) {
        viewer.wrapping = wraps ? .view : .none
    }

    func show(_ conflict: Conflict, changes: FileDiff?) {
        let lines = changes?.hunks.flatMap(\.lines) ?? Self.plainLines(of: conflict)
        var decorations: [Int: TextViewerDecoration] = [:]
        for (index, line) in lines.enumerated() {
            decorations[index] = DiffViewController.decoration(of: line.kind)
        }
        let document = TextDocument(lines: lines.map(\.text), carriageReturns: lines.filter(\.carriageReturn).count)
        viewer.show(TextViewer.Content(document: document, language: SyntaxLanguage(path: conflict.path), decorations: decorations, sideColumn: DiffSideColumn(lines: lines)))
    }

    /// The file as unchanged lines, when there is nothing to compare it with.
    private static func plainLines(of conflict: Conflict) -> [DiffLine] {
        let text: String
        switch conflict.content {
        case .oneSided(let remaining?): text = remaining
        case .resolved(let resolution): text = resolution
        default: return []
        }
        var texts = text.components(separatedBy: "\n")
        if texts.last == "" { texts.removeLast() }
        return texts.enumerated().map { index, text in
            let carriageReturn = text.hasSuffix("\r")
            return DiffLine(kind: .context, text: carriageReturn ? String(text.dropLast()) : text, oldNumber: index + 1, newNumber: index + 1, carriageReturn: carriageReturn)
        }
    }
}
