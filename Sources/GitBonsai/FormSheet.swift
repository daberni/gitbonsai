import AppKit
import GitBonsaiCore
import GitEngine

/// A sheet that asks for the few values of an action: labeled text fields, checkboxes and an optional multi-line message.
/// The confirm button stays disabled while a required value is empty.
@MainActor
final class FormSheet: NSObject, NSTextViewDelegate {
    struct Values {
        let text: [String: String]
        let selectedRef: Ref?
        /// The state of each checkbox, in the order they were added.
        let checked: [Bool]

        var isChecked: Bool { checked.first ?? false }

        /// The trimmed value of a field, or nil when it was left empty.
        func value(_ key: String) -> String? {
            let trimmed = text[key]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return trimmed.isEmpty ? nil : trimmed
        }
    }

    static let messageKey = "message"

    private let alert = NSAlert()
    private let stack = NSStackView()
    private var fields: [(key: String, field: TextInput, required: Bool)] = []
    private var checkboxes: [NSButton] = []
    private var refPicker: RefPicker?
    private var choices: [(key: String, popup: NSPopUpButton, values: [String])] = []
    private var messageView: NSTextView?
    private var messageArea: TextArea?
    private var messageHeight: NSLayoutConstraint?

    /// With `names`, the title stays short and the names show as full pills above `info`, as in a confirmation.
    init(title: LocalizedStringResource, names: RefString? = nil, info: LocalizedStringResource? = nil, confirm: LocalizedStringResource, isDestructive: Bool = false) {
        super.init()
        let confirmButton = alert.addButton(withTitle: confirm.text)
        confirmButton.hasDestructiveAction = isDestructive
        confirmButton.setAccessibilityIdentifier("formSheet.confirm")
        alert.addButton(withTitle: String(localized: "common.cancel", defaultValue: "Cancel", bundle: .module)).setAccessibilityIdentifier("formSheet.cancel")
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Theme.ActionSheet.rowSpacing
        alert.setConfirmation(RefString(title), names: names, info: info.map(RefString.init), stack: stack)
    }

    /// `placeholder` is example input such as `feature/…`, shown as it is.
    func addField(key: String, label: LocalizedStringResource, value: String = "", placeholder: String = "", required: Bool = true) {
        let field = makeField(key: key, value: value, placeholder: placeholder, required: required)
        addRow(label: label, control: field)
    }

    func addRefPicker(key: String, label: LocalizedStringResource, catalog: RefCatalog, selection: RefCatalog.Item?) {
        let picker = RefPicker()
        picker.setCatalog(catalog, selection: selection)
        picker.button.setAccessibilityIdentifier("formSheet.\(key)")
        refPicker = picker
        addRow(label: label, control: picker.button)
    }

    /// A pop-up of exclusive options; `values.text[key]` holds the chosen option's value.
    func addChoice(key: String, label: LocalizedStringResource, options: [(value: String, title: LocalizedStringResource)], selected: String) {
        let popup = NSPopUpButton()
        popup.addItems(withTitles: options.map(\.title.text))
        popup.selectItem(at: options.firstIndex { $0.value == selected } ?? 0)
        choices.append((key, popup, options.map(\.value)))
        addRow(label: label, control: popup)
    }

    func addCheckbox(_ title: LocalizedStringResource, checked: Bool) {
        let title = RefString(title)
        let box = RefCheckbox(checkboxWithTitle: title.plain, target: nil, action: nil)
        if title.containsNames { box.refTitle = title }
        box.state = checked ? .on : .off
        box.setAccessibilityIdentifier("formSheet.checkbox.\(checkboxes.count)")
        checkboxes.append(box)
        stack.addArrangedSubview(box)
    }

    func addMessage(label: LocalizedStringResource, value: String = "") {
        let area = TextArea()
        area.textView.string = value
        area.textView.delegate = self
        messageView = area.textView
        messageArea = area
        addRow(label: label, control: area)
        let height = area.heightAnchor.constraint(equalToConstant: Theme.ActionSheet.messageMinHeight)
        height.isActive = true
        messageHeight = height
        updateConfirm()
    }

    private var values: Values {
        var text = Dictionary(uniqueKeysWithValues: fields.map { ($0.key, $0.field.stringValue) })
        if let messageView { text[Self.messageKey] = messageView.string }
        for choice in choices { text[choice.key] = choice.values[max(choice.popup.indexOfSelectedItem, 0)] }
        return Values(text: text, selectedRef: refPicker?.selection?.ref, checked: checkboxes.map { $0.state == .on })
    }

    private var isComplete: Bool {
        let fieldsComplete = fields.allSatisfy { !$0.required || !$0.field.stringValue.trimmingCharacters(in: .whitespaces).isEmpty }
        let messageComplete = messageView.map { !$0.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? true
        return fieldsComplete && messageComplete
    }

    func run(on window: NSWindow) async -> Values? {
        prepare()
        guard await alert.beginSheet(on: window) == .alertFirstButtonReturn else { return nil }
        return values
    }

    /// Sizes the accessory to its content and lays the alert out; called before the sheet is shown or rendered.
    private func prepare() {
        fitMessage()
        stack.layoutSubtreeIfNeeded()
        stack.frame = NSRect(origin: .zero, size: stack.fittingSize)
        alert.layout()
        alert.window.initialFirstResponder = fields.first?.field.field ?? messageView
        // A long message opens at its first line, not wherever the text system scrolled while it was filled in.
        messageView?.setSelectedRange(NSRange(location: 0, length: 0))
        messageArea?.scrollToTop()
        // Showing the sheet lays the alert out once more and moves the clip view; scroll back once it is up.
        DispatchQueue.main.async { [weak self] in self?.messageArea?.scrollToTop() }
    }

    func textDidChange(_ notification: Notification) {
        updateConfirm()
        if fitMessage() { alert.layout() }
    }

    /// Lets the message box follow its text between its minimum and maximum height; true when the height changed.
    @discardableResult
    private func fitMessage() -> Bool {
        guard let area = messageArea, let height = messageHeight else { return false }
        let wanted = min(max(area.contentHeight(width: Theme.ActionSheet.fieldWidth), Theme.ActionSheet.messageMinHeight), Theme.ActionSheet.messageMaxHeight)
        guard wanted != height.constant else { return false }
        height.constant = wanted
        stack.layoutSubtreeIfNeeded()
        stack.frame.size = stack.fittingSize
        return true
    }

    /// A focused field gets Esc and Return before the alert's key equivalents, so the form presses the buttons itself: Esc cancels with the text kept as typed, Return in a single-line field confirms.
    private func fieldCommand(_ commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)), let confirm = alert.buttons.first, confirm.isEnabled {
            confirm.performClick(nil)
            return true
        }
        return cancels(commandSelector)
    }

    /// The multi-line message keeps Return for new lines.
    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        cancels(commandSelector)
    }

    private func cancels(_ commandSelector: Selector) -> Bool {
        guard commandSelector == #selector(NSResponder.cancelOperation(_:)), let cancel = alert.cancelButton else { return false }
        cancel.performClick(nil)
        return true
    }

    private func updateConfirm() {
        alert.buttons.first?.isEnabled = isComplete
    }

    private func makeField(key: String, value: String, placeholder: String, required: Bool) -> TextInput {
        let field = TextInput(placeholder: placeholder)
        field.stringValue = value
        field.onChange = { [weak self] _ in self?.updateConfirm() }
        field.onCommand = { [weak self] command in self?.fieldCommand(command) ?? false }
        field.field.setAccessibilityIdentifier("formSheet.\(key)")
        fields.append((key, field, required))
        updateConfirm()
        return field
    }

    private func addRow(label: LocalizedStringResource, control: NSView) {
        stack.addArrangedSubview(SheetSupport.captionRow(label, control: control, width: Theme.ActionSheet.fieldWidth))
    }
}

/// A checkbox whose title shows names as pills. In a sheet it keeps the pills as first drawn when the sheet takes another appearance, so the title is built again for each one.
private final class RefCheckbox: NSButton {
    var refTitle: RefString? { didSet { showRefTitle() } }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        showRefTitle()
    }

    private func showRefTitle() {
        guard let refTitle, let font else { return }
        attributedTitle = RefText.attributed(refTitle, font: font, color: Theme.ink)
    }
}
