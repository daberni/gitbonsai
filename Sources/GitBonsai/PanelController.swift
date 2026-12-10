import GitBonsaiCore
import AppKit

/// Shows the panel of a `PanelDescribing` source as a popover next to its sidebar row.
@MainActor
final class PanelController {
    private let source: any PanelDescribing

    init(source: any PanelDescribing) {
        self.source = source
    }

    private lazy var popover: PanelPopover = {
        let spec = source.panelSpec()
        let list = PanelListView(title: spec.title, empty: spec.empty, noMatch: spec.noMatch, filterPlaceholder: spec.filterPlaceholder)
        list.onSelect = spec.onSelect
        list.onActivate = spec.onActivate
        list.actions = spec.actions
        return PanelPopover(list: list)
    }()

    var list: PanelListView { popover.list }
    var isShown: Bool { popover.isShown }

    /// The list opens once its rows are read; by then the tab may be in the background or closed, and the popover stays away.
    func show(relativeTo rect: NSRect, of view: NSView) {
        Task {
            await source.loadPanel()
            guard view.window?.isVisible == true, !popover.isShown else { return }
            contentChanged()
            popover.show(relativeTo: rect, of: view)
        }
    }

    func contentChanged() {
        let content = source.panelContent
        list.scopes = content.scopes
        list.note = content.note
        list.isBusy = content.isBusy
        list.show(content.rows)
        popover.fitContent()
    }

    func close() {
        popover.close()
    }

    func stayingOpen<T>(_ body: () async -> T) async -> T {
        await popover.stayingOpen(body)
    }
}
