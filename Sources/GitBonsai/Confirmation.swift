import Foundation

/// A question to the user with a few buttons, as a value: what it says, which buttons it offers and what each one means. `Prompting` shows it; the answer is the `Choice` of the button pressed.
/// A button without a choice changes nothing, such as Cancel; dismissing the question without a button answers the same.
struct Confirmation<Choice> {
    enum Style {
        case warning, informational
    }

    /// Which button Return presses. A question whose first button loses work for good keeps it off Return, so only a deliberate click discards.
    enum ReturnKey {
        case first, cancel
    }

    struct Button {
        let title: String
        let choice: Choice?
        var isDestructive = false
    }

    /// A checkbox below the text that widens or narrows what the confirmed choice does, such as moving untracked files to the Trash too.
    struct Option {
        let title: String
        var isChecked = false
    }

    struct Answer {
        let choice: Choice?
        /// The checkbox of `option` as it was left; false without one.
        var isOptionChecked = false
    }

    let title: RefString
    /// The names it acts on, shown as full pills on a line of their own between the short title and `info`; nil puts `info` right below the title.
    var names: RefString?
    var info: RefString
    /// The buttons from right to left; the first is the default. Without any, the question is a notice with OK.
    var buttons: [Button]
    var style: Style = .warning
    var returnKey: ReturnKey = .first
    var option: Option?

    init(title: RefString, names: RefString? = nil, info: RefString = RefString(verbatim: ""), buttons: [Button], style: Style = .warning, returnKey: ReturnKey = .first, option: Option? = nil) {
        self.title = title
        self.names = names
        self.info = info
        self.buttons = buttons
        self.style = style
        self.returnKey = returnKey
        self.option = option
    }

    init(title: LocalizedStringResource, names: RefString? = nil, info: LocalizedStringResource? = nil, buttons: [Button], style: Style = .warning, returnKey: ReturnKey = .first, option: Option? = nil) {
        self.init(title: RefString(title), names: names, info: info.map(RefString.init) ?? RefString(verbatim: ""), buttons: buttons, style: style, returnKey: returnKey, option: option)
    }
}

extension Confirmation.Button {
    static var cancel: Self { Self(title: String(localized: "common.cancel", defaultValue: "Cancel", bundle: .module), choice: nil) }
    static var ok: Self { Self(title: String(localized: "common.ok", defaultValue: "OK", bundle: .module), choice: nil) }
}

extension Confirmation where Choice == Bool {
    /// A confirm button and Cancel; `destructive` marks the confirm button red, and `protectsReturn` keeps it off Return.
    static func question(_ title: LocalizedStringResource, names: RefString? = nil, info: RefString? = nil, confirm: LocalizedStringResource, destructive: Bool = true, protectsReturn: Bool = false, style: Style = .warning) -> Self {
        Self(title: RefString(title), names: names, info: info ?? RefString(verbatim: ""), buttons: [Button(title: confirm.text, choice: true, isDestructive: destructive), .cancel], style: style, returnKey: protectsReturn ? .cancel : .first)
    }
}

extension Confirmation.Answer where Choice == Bool {
    var isConfirmed: Bool { choice == true }
}
