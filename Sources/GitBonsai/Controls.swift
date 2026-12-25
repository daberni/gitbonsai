import GitBonsaiCore
import AppKit

/// A native push button in the size macOS gives the buttons of a dialog, coloured by what it does.
final class PushButton: NSButton {
    enum Role {
        case standard
        /// The main action of a form: filled with the accent colour also without being the ⏎ default.
        case primary
        /// Can lose work, in the main window where it shows all the time: only its title is red.
        case quietDestructive
        /// Loses work, in the dialog that confirms it: white on solid red. The system's own destructive style, red on pale red, is too faint to read.
        case destructive
    }

    private let role: Role

    init(_ title: String, role: Role = .standard, size: NSControl.ControlSize = Theme.Dialog.buttonSize) {
        self.role = role
        super.init(frame: .zero)
        self.title = title
        bezelStyle = .push
        controlSize = size
        hasDestructiveAction = role == .destructive || role == .quietDestructive
        showRole()
    }

    required init?(coder: NSCoder) { nil }

    override var isEnabled: Bool { didSet { showRole() } }

    /// A disabled button stays grey: AppKit fades title and fill of a coloured one until the title cannot be read.
    private func showRole() {
        tintProminence = role == .primary && isEnabled ? .primary : .automatic
        bezelColor = role == .destructive && isEnabled ? Theme.Dialog.destructive : nil
        guard role == .quietDestructive else { return }
        let font = NSFont.systemFont(ofSize: NSFont.systemFontSize(for: controlSize))
        attributedTitle = NSAttributedString(string: title, attributes: [.font: font, .foregroundColor: isEnabled ? Theme.persimmon : .disabledControlTextColor])
    }

    /// Pressing ⌘⏎ anywhere in the window presses it.
    func respondToCommandReturn() {
        keyEquivalent = "\r"
        keyEquivalentModifierMask = .command
    }
}

/// A native checkbox; its title may name refs, which show as pills.
final class Checkbox: NSButton {
    var isOn: Bool {
        get { state == .on }
        set { state = newValue ? .on : .off }
    }

    private let label: RefString

    init(_ label: RefString) {
        self.label = label
        super.init(frame: .zero)
        setButtonType(.switch)
        title = label.plain
        showPills()
    }

    convenience init(_ title: String) {
        self.init(RefString(verbatim: title))
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        showPills()
    }

    /// The button cell draws a pill once and keeps the image, in the app's appearance rather than the window's, so each appearance gets pills of its own.
    private func showPills() {
        guard label.containsNames, let font else { return }
        attributedTitle = RefText.attributed(label, font: font, color: Theme.ink, appearance: effectiveAppearance)
    }
}
