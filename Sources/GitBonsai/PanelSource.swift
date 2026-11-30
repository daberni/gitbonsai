import Foundation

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

/// An action group behind a sidebar panel: what the panel offers, and the rows it reads before it opens.
@MainActor
protocol PanelSource: AnyObject {
    var panelSpec: PanelSpec { get }
    /// The panel once the tab shows one; the group sends it new content and closes it.
    var panel: (any PanelPresenting)? { get set }
    /// Reads the rows and sends them to `panel`; awaited before the panel opens.
    func loadPanel() async
}

/// A shown sidebar panel, as the action group behind it uses it.
@MainActor
protocol PanelPresenting: AnyObject {
    var isShown: Bool { get }
    func show(_ content: PanelContent)
    func close()
    /// Keeps the panel open behind a question while `body` runs.
    func stayingOpen<T>(_ body: () async -> T) async -> T
    /// Offers `entries` in a menu below the panel's button titled `action`; false when there is no such button.
    func offer(_ entries: [MenuEntry], below action: LocalizedStringResource) -> Bool
}
