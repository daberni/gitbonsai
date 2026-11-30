import AppKit

/// Shows the panel of a `PanelSource` as a popover next to its sidebar row.
@MainActor
final class PanelController: PanelPresenting {
    let popover: PanelPopover
    private let source: any PanelSource

    init(source: any PanelSource) {
        let spec = source.panelSpec
        let list = PanelListView(title: spec.title, empty: spec.empty, noMatch: spec.noMatch, filterPlaceholder: spec.filterPlaceholder)
        list.onSelect = spec.onSelect
        list.onActivate = spec.onActivate
        list.actions = spec.actions
        popover = PanelPopover(list: list)
        self.source = source
        source.panel = self
    }

    var list: PanelListView { popover.list }
    var isShown: Bool { popover.isShown }

    /// The list opens once its rows are read; by then the tab may be in the background or closed, and the popover stays away.
    func show(relativeTo rect: NSRect, of view: NSView) {
        Task {
            await source.loadPanel()
            guard view.window?.isVisible == true, !popover.isShown else { return }
            popover.show(relativeTo: rect, of: view)
        }
    }

    func show(_ content: PanelContent) {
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

    func offer(_ entries: [MenuEntry], below action: LocalizedStringResource) -> Bool {
        guard let button = list.footerButtons.first(where: { $0.title == action.text }) else { return false }
        MenuAdapter.menu([entries]).popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + Theme.Space.xs), in: button)
        return true
    }
}
