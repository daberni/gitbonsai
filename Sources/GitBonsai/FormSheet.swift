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

    private let dialog: DialogSheet
    private let stack = NSStackView()
    private var fields: [(key: String, field: TextInput, required: Bool)] = []
    private var checkboxes: [Checkbox] = []
    private var refPicker: RefPicker?
    private var choices: [(key: String, popup: NSPopUpButton, values: [String])] = []
    private var messageView: NSTextView?
    private var messageArea: TextArea?
    private var messageHeight: NSLayoutConstraint?
    private var width = Theme.ActionSheet.fieldWidth

    init(title: LocalizedStringResource, info: LocalizedStringResource? = nil, confirm: LocalizedStringResource, isDestructive: Bool = false) {
        dialog = DialogSheet(title: RefString(title), info: info.map(RefString.init))
        super.init()
        dialog.addButton(confirm.text, isDestructive: isDestructive).setAccessibilityIdentifier("formSheet.confirm")
        dialog.addButton(String(localized: "common.cancel", defaultValue: "Cancel", bundle: .module)).setAccessibilityIdentifier("formSheet.cancel")
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Theme.ActionSheet.rowSpacing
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
        picker.button.setAccessibilityLabel(label.text)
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
        let box = Checkbox(RefString(title))
        box.isOn = checked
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
        return Values(text: text, selectedRef: refPicker?.selection?.ref, checked: checkboxes.map(\.isOn))
    }

    private var isComplete: Bool {
        let fieldsComplete = fields.allSatisfy { !$0.required || !$0.field.stringValue.trimmingCharacters(in: .whitespaces).isEmpty }
        let messageComplete = messageView.map { !$0.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? true
        return fieldsComplete && messageComplete
    }

    func run(on window: NSWindow) async -> Values? {
        prepare()
        guard await dialog.run(on: window) == 0 else { return nil }
        return values
    }

    /// Lays the sheet out before it is shown.
    private func prepare() {
        if !stack.arrangedSubviews.isEmpty {
            dialog.addContent(stack)
            // A long title widens the sheet; the fields fill it.
            width = dialog.contentWidth
            stack.widthAnchor.constraint(equalToConstant: width).isActive = true
        }
        fitMessage()
        dialog.layout()
        dialog.window.initialFirstResponder = fields.first?.field.field ?? messageView
        // A long message opens at its first line, not wherever the text system scrolled while it was filled in.
        messageView?.setSelectedRange(NSRange(location: 0, length: 0))
        messageArea?.scrollToTop()
        // Showing the sheet lays it out once more and moves the clip view; scroll back once it is up.
        DispatchQueue.main.async { [weak self] in self?.messageArea?.scrollToTop() }
    }

    func textDidChange(_ notification: Notification) {
        updateConfirm()
        if fitMessage() { dialog.layout() }
    }

    /// Lets the message box follow its text between its minimum and maximum height; true when the height changed.
    @discardableResult
    private func fitMessage() -> Bool {
        guard let area = messageArea, let height = messageHeight else { return false }
        let wanted = min(max(area.contentHeight(width: width), Theme.ActionSheet.messageMinHeight), Theme.ActionSheet.messageMaxHeight)
        guard wanted != height.constant else { return false }
        height.constant = wanted
        return true
    }

    /// A focused field gets Esc and Return before the sheet's buttons, so the form answers itself: Esc cancels with the text kept as typed, Return in a single-line field confirms.
    private func fieldCommand(_ commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)), let confirm = dialog.buttons.first, confirm.isEnabled {
            confirm.performClick(nil)
            return true
        }
        return cancels(commandSelector)
    }

    /// The multi-line message keeps Return for new lines; Tab moves between the controls as in the other fields.
    func textView(_ textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        switch commandSelector {
        case #selector(NSResponder.insertTab(_:)): textView.window?.selectNextKeyView(nil)
        case #selector(NSResponder.insertBacktab(_:)): textView.window?.selectPreviousKeyView(nil)
        default: return cancels(commandSelector)
        }
        return true
    }

    private func cancels(_ commandSelector: Selector) -> Bool {
        guard commandSelector == #selector(NSResponder.cancelOperation(_:)) else { return false }
        dialog.cancel()
        return true
    }

    private func updateConfirm() {
        dialog.buttons.first?.isEnabled = isComplete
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
        let row = SheetSupport.captionRow(label, control: control)
        stack.addArrangedSubview(row)
        row.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        row.widthAnchor.constraint(greaterThanOrEqualToConstant: Theme.ActionSheet.fieldWidth).isActive = true
    }
}
