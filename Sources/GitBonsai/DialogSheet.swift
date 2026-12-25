import AppKit
import GitBonsaiCore

/// The app's one sheet for a question, a form or a failure: title, names, text, further content and the buttons at the bottom right.
/// It stands in for NSAlert, whose buttons accept no colour of their own and whose title takes no pills.
@MainActor
final class DialogSheet {
    enum Kind {
        case question
        /// Something went wrong: wider, with a warning glyph and text that can be copied.
        case failure
    }

    private typealias M = Theme.Dialog

    let window = SheetWindow(contentRect: NSRect(x: 0, y: 0, width: 1, height: 1), styleMask: [.titled, .docModalWindow], backing: .buffered, defer: false)
    private(set) var buttons: [NSButton] = []
    private let title: RefString
    private let names: RefString?
    private let info: RefString?
    private let kind: Kind
    private var contents: [NSView] = []
    private var isBuilt = false
    private var pressedIndex: Int?

    init(title: RefString, names: RefString? = nil, info: RefString? = nil, kind: Kind = .question) {
        self.title = title
        self.names = names
        self.info = info
        self.kind = kind
        window.title = title.plain
        // Not a button: a notice may offer only OK and a destructive way out, and Esc must change nothing.
        window.onCancel = { [weak self] in self?.cancel() }
        // While a sheet is shown AppKit empties the default button's key equivalent, so only the window still knows which one it is.
        window.onReturn = { [weak window] in window?.defaultButtonCell?.performClick(nil) }
    }

    /// The first button is the default one; they show from right to left.
    @discardableResult
    func addButton(_ title: String, isDestructive: Bool = false) -> NSButton {
        let button = PushButton(title, role: isDestructive ? .destructive : .standard)
        button.target = self
        button.action = #selector(pressed(_:))
        if buttons.isEmpty { button.keyEquivalent = "\r" }
        buttons.append(button)
        return button
    }

    /// Adds `view` below the text; the sheet is at least as wide as it.
    func addContent(_ view: NSView) {
        contents.append(view)
    }

    /// Adds git's output, collapsed; the sheet grows and shrinks with it.
    func addDetails(_ details: String, pasteboard: Pasteboard) {
        let view = FailureDetailsView(details: details, width: M.failureWidth, pasteboard: pasteboard)
        view.onToggle = { [weak window] in window?.fitSheetToContent(animate: window?.isVisible == true) }
        addContent(view)
    }

    /// Builds the sheet on the first call and fits it to its content.
    func layout() {
        if !isBuilt {
            isBuilt = true
            window.contentView = root()
        }
        window.fitSheetToContent()
    }

    /// Shows the sheet on `parent` and waits; the index of the pressed button, or nil when it was dismissed.
    func run(on parent: NSWindow) async -> Int? {
        layout()
        return await window.runSheet(on: parent) == .OK ? pressedIndex : nil
    }

    func cancel() {
        window.endSheet(with: .cancel)
    }

    @objc private func pressed(_ sender: NSButton) {
        pressedIndex = buttons.firstIndex(of: sender)
        window.endSheet(with: .OK)
    }

    // MARK: - Layout

    private var buttonRowWidth: CGFloat {
        buttons.map(\.intrinsicContentSize.width).reduce(0, +) + CGFloat(max(buttons.count - 1, 0)) * M.buttonGap
    }

    /// The width between the paddings, for the title, buttons and content added so far.
    var contentWidth: CGFloat {
        let titleWidth = RefText.fullWidth(title, font: Theme.title) + 2 * M.labelInset
        let minimum = kind == .failure ? M.failureWidth : M.questionWidth
        return max(minimum, contents.map(\.fittingSize.width).max() ?? 0, min(max(buttonRowWidth, titleWidth), M.failureWidth))
    }

    private func root() -> NSView {
        let width = contentWidth
        var rows = [header(width: width)]
        if let names { rows.append(ConfirmationBody(names: names, width: width)) }
        if let info, !info.plain.isEmpty {
            let label = Self.label(info, font: Theme.body, width: width)
            label.isSelectable = kind == .failure
            rows.append(label)
        }
        rows += contents
        let footer = buttonRowWidth > width ? buttonColumn() : buttonRow()
        rows.append(footer)

        let stack = NSStackView(views: rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = M.spacing
        stack.setCustomSpacing(Theme.Space.l, after: rows[rows.count - 2])
        stack.translatesAutoresizingMaskIntoConstraints = false
        let root = NSView()
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.widthAnchor.constraint(equalToConstant: width),
            footer.widthAnchor.constraint(equalTo: stack.widthAnchor),
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: M.padding),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: M.padding),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -M.padding),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -M.padding),
        ])
        return root
    }

    private func header(width: CGFloat) -> NSView {
        let headingWidth = kind == .failure ? width - M.glyph - Theme.Space.s : width
        let heading = Self.label(title, font: Theme.title, width: headingWidth)
        heading.setAccessibilityLabel(title.plain)
        heading.setAccessibilityIdentifier("dialog.title")
        guard kind == .failure else { return heading }
        let glyph = NSImageView(image: NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: String(localized: "failure.sheet.error", defaultValue: "Error", bundle: .module)) ?? NSImage())
        glyph.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: M.glyph, weight: .regular)
        glyph.contentTintColor = Theme.ochre
        let header = NSStackView(views: [glyph, heading])
        header.alignment = .firstBaseline
        header.spacing = Theme.Space.s
        return header
    }

    private func buttonRow() -> NSView {
        let group = NSStackView(views: buttons.reversed())
        group.spacing = M.buttonGap
        return NSStackView(views: [NSView(), group])
    }

    /// Buttons too wide for one row stack at full width with the default one on top, as in a macOS alert.
    private func buttonColumn() -> NSView {
        let column = NSStackView(views: buttons)
        column.orientation = .vertical
        column.spacing = M.buttonGap
        for button in buttons { button.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true }
        return column
    }

    private static func label(_ text: RefString, font: NSFont, width: CGFloat) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: "")
        label.isSelectable = false
        label.font = font
        label.textColor = Theme.ink
        label.preferredMaxLayoutWidth = width
        label.setText(text, lineWidth: width - 2 * M.labelInset)
        return label
    }
}

extension DialogSheet {
    /// The sheet that asks `confirmation`.
    convenience init<Choice>(_ confirmation: Confirmation<Choice>, kind: Kind = .question) {
        self.init(title: confirmation.title, names: confirmation.names, info: confirmation.info, kind: kind)
        for button in confirmation.buttons {
            addButton(button.title, isDestructive: button.isDestructive).toolTip = button.toolTip
        }
        if confirmation.returnKey == .cancel, let first = buttons.first, let cancel = buttons.last, first !== cancel {
            first.keyEquivalent = ""
            cancel.keyEquivalent = "\r"
        }
    }
}
