import AppKit
import GitBonsaiCore

/// A way forward that a failure sheet offers, such as "Stash changes and try again". The first one is the sheet's default button.
typealias FailureAction = Confirmation<@MainActor () -> Void>.Button

/// The sheet of a failed git command: a title, one sentence of what happened, the ways forward as buttons and git's output collapsed below.
/// Without a way forward it has only "OK"; with one, "Cancel" closes it and the first action is the default button.
@MainActor
final class FailureSheet<Choice> {
    private typealias M = Theme.Failure

    private let window: SheetWindow
    private let title: RefString
    private let summary: RefString
    private let actions: [Confirmation<Choice>.Button]
    private let details: FailureDetailsView?
    /// The action each button stands for; nil for cancel and OK.
    private var choices: [ObjectIdentifier: Choice] = [:]
    private var chosen: Choice?

    init(title: RefString, summary: RefString, details: String?, actions: [Confirmation<Choice>.Button], pasteboard: Pasteboard) {
        self.title = title
        self.summary = summary
        self.actions = actions
        let contentWidth = M.width - 2 * M.padding
        self.details = details.map { FailureDetailsView(details: $0, width: contentWidth, pasteboard: pasteboard) }
        window = SheetWindow(contentRect: NSRect(origin: .zero, size: NSSize(width: M.width, height: M.width)), styleMask: [.titled, .docModalWindow], backing: .buffered, defer: false)
        window.title = title.plain
        window.contentView = layout(contentWidth: contentWidth)
        window.onCancel = { [weak self] in self?.finish(nil) }
        window.onReturn = { [weak self] in self?.finish(self?.actions.first?.choice) }
        self.details?.onToggle = { [weak self] in self?.fitToContent() }
    }

    private func layout(contentWidth: CGFloat) -> NSView {
        let glyph = NSImageView(image: NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: String(localized: "failure.sheet.error", defaultValue: "Error", bundle: .module)) ?? NSImage())
        glyph.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: M.glyph, weight: .regular)
        glyph.contentTintColor = Theme.ochre
        let heading = NSTextField(wrappingLabelWithString: "")
        heading.font = Theme.title
        heading.textColor = Theme.ink
        heading.setText(title)
        heading.preferredMaxLayoutWidth = contentWidth - M.glyph - Theme.Space.s
        let header = NSStackView(views: [glyph, heading])
        header.alignment = .firstBaseline
        header.spacing = Theme.Space.s

        let sentence = NSTextField(wrappingLabelWithString: "")
        sentence.font = Theme.body
        sentence.textColor = Theme.ink
        sentence.setText(summary)
        sentence.isSelectable = true
        sentence.preferredMaxLayoutWidth = contentWidth

        var rows: [NSView] = [header, sentence]
        if let details { rows.append(details) }
        rows.append(buttonRow(contentWidth: contentWidth))
        let stack = NSStackView(views: rows)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = M.spacing
        stack.setCustomSpacing(Theme.Space.s, after: header)
        stack.translatesAutoresizingMaskIntoConstraints = false
        for row in rows { row.widthAnchor.constraint(lessThanOrEqualToConstant: contentWidth).isActive = true }
        rows.last?.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true

        let root = NSView()
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            root.widthAnchor.constraint(equalToConstant: M.width),
            stack.topAnchor.constraint(equalTo: root.topAnchor, constant: M.padding),
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: M.padding),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -M.padding),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -M.padding),
        ])
        return root
    }

    /// Right-aligned like a macOS alert: cancel, the further actions, the default action last. When they do not fit in one row, they stack at full width with the default action on top, as macOS alerts do.
    private func buttonRow(contentWidth: CGFloat) -> NSView {
        var controls: [NSControl] = []
        if actions.isEmpty {
            controls.append(button(PrimaryButton(title: String(localized: "common.ok", defaultValue: "OK", bundle: .module)), choice: nil))
        } else {
            controls.append(button(SecondaryButton(title: String(localized: "common.cancel", defaultValue: "Cancel", bundle: .module)), choice: nil))
            for action in actions.dropFirst() {
                let control = SecondaryButton(title: action.title)
                if action.isDestructive { control.tint = Theme.persimmon }
                controls.append(button(control, choice: action.choice))
            }
            controls.append(button(PrimaryButton(title: actions[0].title), choice: actions[0].choice))
        }
        let rowWidth = controls.map(\.intrinsicContentSize.width).reduce(0, +) + CGFloat(controls.count - 1) * M.buttonGap
        guard rowWidth > contentWidth else {
            let group = NSStackView(views: controls)
            group.spacing = M.buttonGap
            return NSStackView(views: [NSView(), group])
        }
        let column = NSStackView(views: controls.reversed())
        column.orientation = .vertical
        column.spacing = M.buttonGap
        for control in controls { control.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true }
        return column
    }

    private func button(_ control: NSControl, choice: Choice?) -> NSControl {
        control.target = self
        control.action = #selector(pressed(_:))
        choices[ObjectIdentifier(control)] = choice
        return control
    }

    @objc private func pressed(_ sender: NSControl) {
        finish(choices[ObjectIdentifier(sender)])
    }

    /// Shows the sheet on `parent` and waits; the button’s value, or nil for cancel or OK.
    func run(on parent: NSWindow) async -> Choice? {
        fitToContent()
        return await window.runSheet(on: parent) == .OK ? chosen : nil
    }

    private func finish(_ choice: Choice?) {
        chosen = choice
        window.endSheet(with: choice == nil ? .cancel : .OK)
    }

    /// The sheet takes the height its content needs; its top edge stays where it is.
    private func fitToContent() {
        window.fitSheetToContent(animate: window.isVisible)
    }
}
