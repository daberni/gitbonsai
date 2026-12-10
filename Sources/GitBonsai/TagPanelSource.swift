import Foundation
import GitBonsaiCore
import GitEngine

/// The Tags list of the sidebar: its texts and buttons, and its rows from where each tag exists.
@MainActor
struct TagPanelSource: PanelDescribing {
    weak var controller: RepositoryViewController?

    func loadPanel() async { await controller?.viewModel.loader.reloadRemoteTags() }

    func panelSpec() -> PanelSpec {
        // A tag only on a remote can only be fetched; the buttons for a local tag make room for "Fetch Tag".
        let isLocal: (String?) -> Bool = { [weak controller] id in id.map { controller?.viewModel.state.snapshot.refs.tag(.tag($0)) != nil } ?? true }
        let actions = [
            PanelAction(LocalizedStringResource("tag.action.checkout", defaultValue: "Checkout", bundle: .module), isShown: isLocal, entry: { [weak controller] id in controller?.tagCheckoutEntry(.tag(id)) }),
            syncAction(LocalizedStringResource("tag.action.push", defaultValue: "Push Tag", bundle: .module), isShown: isLocal),
            syncAction(LocalizedStringResource("tag.action.fetch", defaultValue: "Fetch Tag", bundle: .module), isShown: { !isLocal($0) }),
            PanelAction(LocalizedStringResource("common.delete", defaultValue: "Delete", bundle: .module), isDestructive: true, isShown: isLocal, entry: { [weak controller] id in
                let name = Ref.tag(id)
                guard let controller, let tag = controller.viewModel.state.snapshot.refs.tag(name) else { return nil }
                return controller.deleteTag.localEntry(name, at: tag.commit)
            }),
            PanelAction(LocalizedStringResource("tag.action.copyName", defaultValue: "Copy Tag", bundle: .module), entry: { [weak controller] id in controller?.copyCommands.copyTag(.tag(id)) }),
        ]
        // The list names its rows by the tag's short name.
        let activate: (String) -> Void = { [weak controller] id in
            let name = Ref.tag(id)
            guard let controller, controller.viewModel.state.snapshot.refs.tag(name) != nil else { return }
            controller.history.jumpToTag(name)
            controller.tagPanel.close()
        }
        return PanelSpec(title: LocalizedStringResource("tag.panel.title", defaultValue: "Tags", bundle: .module), empty: LocalizedStringResource("tag.panel.empty", defaultValue: "No tags", bundle: .module), noMatch: LocalizedStringResource("tag.panel.noMatch", defaultValue: "No matching tags", bundle: .module), filterPlaceholder: LocalizedStringResource("tag.panel.filter", defaultValue: "Filter tags", bundle: .module), actions: actions, onSelect: { [weak controller] name in if let controller { controller.history.jumpToTag(.tag(name)) } }, onActivate: activate)
    }

    var panelContent: PanelContent {
        guard let state = controller?.viewModel.state else { return PanelContent(rows: []) }
        let refs = state.snapshot.refs
        let remotes = state.snapshot.remotes
        let tags = refs.tags.sorted { $0.date > $1.date }
        let rows = TagRows(tags: tags, remotes: remotes, states: state.remoteTags.states(for: remotes, local: tags, otherLocal: refs.otherTags))
        return PanelContent(rows: rows.rows, scopes: rows.scopes, note: RemoteTagNote(state.remoteTags, remotes: remotes)?.text, isBusy: state.remoteTags.isAsking(remotes))
    }

    /// Push or fetch: the remote's entry runs at once, several remotes open as a menu below the button.
    private func syncAction(_ title: LocalizedStringResource, isShown: @escaping (String?) -> Bool) -> PanelAction {
        PanelAction(title, isShown: isShown) { [weak controller] id in
            guard let controller else { return [] }
            return controller.syncTag.sections(for: .tag(id), commit: nil, state: controller.viewModel.state).sync
        }
    }
}
