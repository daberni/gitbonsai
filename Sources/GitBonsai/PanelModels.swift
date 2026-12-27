import AppKit
import GitBonsaiCore

/// One entry of a sidebar panel: two lines, a glyph on the left and the age and short SHA on the right.
struct PanelRow: Equatable {
    let id: String
    let glyph: NSImage
    let title: String
    /// Drawn after the title in muted ink, for example ◆ for an annotated tag.
    let marker: String?
    let tooltip: String?
    let detail: String
    /// Nil for an entry that exists only elsewhere, a tag not fetched yet for instance.
    let date: Date?
    let sha: String
    /// Extra words the filter matches besides the title.
    let searchText: String
    /// Small marks before the age, such as where a tag exists.
    var badges: [PanelBadge] = []
    /// A row that needs attention gets a clay wash.
    var isHighlighted = false
    /// A row that is not here yet draws its title and glyph muted.
    var isDimmed = false
}

/// A glyph with an optional caption, drawn on the first line of a row.
struct PanelBadge: Equatable {
    enum Tone: Equatable { case muted, faint, alert }

    let glyph: NSImage
    let label: String?
    let tone: Tone
}

/// A choice in the filter's menu that narrows the list to some entries, by their id.
struct PanelScope {
    let title: String
    /// Shown in the empty list when no entry is in this scope.
    let empty: String
    let includes: (String) -> Bool
}

/// A button below the list that acts on the selected entry.
struct PanelAction {
    let title: String
    let isDestructive: Bool
    let isEnabled: (String) -> Bool
    /// Whether the button is there at all for the selected entry, or with nil for no selection; for actions that only some kinds of entries have.
    let isShown: (String?) -> Bool
    /// Runs for the selected entry; `button` is the footer button clicked, for a menu shown below it.
    let perform: (_ id: String, _ button: NSView) -> Void

    /// A footer shortcut for the row menu's entries: a single one runs on click, several open as a menu below the button. They are resolved again on click, as the repository may have changed.
    @MainActor
    init(_ title: LocalizedStringResource, isDestructive: Bool = false, isShown: @escaping (String?) -> Bool = { _ in true }, entries: @escaping (String) -> [MenuEntry]) {
        self.title = title.text
        self.isDestructive = isDestructive
        self.isShown = isShown
        isEnabled = { entries($0).contains { $0.isEnabled } }
        perform = { id, button in
            let choices = entries(id)
            guard choices.contains(where: \.isEnabled) else { return }
            if choices.count == 1, case .action(let run) = choices[0].content { return run() }
            MenuAdapter.menu([choices]).popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + Theme.Space.xs), in: button)
        }
    }

    @MainActor
    init(_ title: LocalizedStringResource, isDestructive: Bool = false, isShown: @escaping (String?) -> Bool = { _ in true }, entry: @escaping (String) -> MenuEntry?) {
        self.init(title, isDestructive: isDestructive, isShown: isShown, entries: { [entry($0)].compactMap { $0 } })
    }
}

/// What a sidebar panel says and offers, as data: its texts, the buttons below the list, and what selecting and activating a row does. `PanelController` shows it as a popover.
@MainActor
struct PanelSpec {
    let title: LocalizedStringResource
    let empty: LocalizedStringResource
    let noMatch: LocalizedStringResource
    let filterPlaceholder: LocalizedStringResource
    let actions: [PanelAction]
    let onSelect: (String) -> Void
    let onActivate: (String) -> Void
}

/// What a panel lists now.
struct PanelContent {
    var rows: [PanelRow]
    var scopes: [PanelScope] = []
    /// A quiet line below the list, such as which remotes did not answer.
    var note: String?
    /// Some rows are still on their way.
    var isBusy = false
}

/// The content and actions for a sidebar popover.
@MainActor
protocol PanelDescribing {
    func loadPanel() async
    func panelSpec() -> PanelSpec
    var panelContent: PanelContent { get }
}
