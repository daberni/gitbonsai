import Foundation
import GitBonsaiCore
import GitEngine

/// The sidebar's stash popover reads its rows from the snapshot and routes its own selection and buttons.
@MainActor
struct StashPanelSource: PanelDescribing {
    weak var controller: RepositoryViewController?

    var panelContent: PanelContent {
        let stashes = controller?.viewModel.state.snapshot.stashes ?? []
        return PanelContent(rows: stashes.map { stash in
            let detail = [stash.selector, stash.branch ?? String(localized: "common.detachedHead", defaultValue: "Detached HEAD", bundle: .module)].joined(separator: " · ")
            return PanelRow(id: stash.commitID.rawValue, glyph: .stashBowl, title: stash.text, marker: nil, tooltip: nil, detail: detail, date: stash.date, sha: stash.commitID.short, searchText: stash.message)
        })
    }

    func loadPanel() async {}

    func panelSpec() -> PanelSpec {
        let actions = [
            PanelAction(LocalizedStringResource("stash.action.showDiff", defaultValue: "Show Diff", bundle: .module), entry: { [weak controller] id in
                MenuEntry(LocalizedStringResource("stash.action.showDiff", defaultValue: "Show Diff", bundle: .module)) { controller?.showStashDiff(ObjectName(id)) }
            }),
            PanelAction(LocalizedStringResource("stash.action.apply", defaultValue: "Apply Stash", bundle: .module), entry: { [weak controller] id in
                guard let controller else { return nil }
                return controller.applyStash.applyEntry(for: ObjectName(id), state: controller.viewModel.state)
            }),
            PanelAction(CommandSpec.pop.title, entry: { [weak controller] id in
                guard let controller else { return nil }
                return controller.applyStash.popEntry(for: ObjectName(id), state: controller.viewModel.state)
            }),
            PanelAction(LocalizedStringResource("commit.menu.createBranch", defaultValue: "Create Branch…", bundle: .module), entry: { [weak controller] id in
                guard let controller else { return nil }
                return controller.branchFromStash.entry(for: ObjectName(id), state: controller.viewModel.state)
            }),
            PanelAction(LocalizedStringResource("stash.action.drop", defaultValue: "Drop Stash…", bundle: .module), isDestructive: true, entry: { [weak controller] id in
                guard let controller else { return nil }
                return controller.dropStash.entry(for: ObjectName(id), state: controller.viewModel.state)
            }),
        ]
        return PanelSpec(title: LocalizedStringResource("stash.panel.title", defaultValue: "Stashes", bundle: .module), empty: LocalizedStringResource("stash.panel.empty", defaultValue: "No stashes", bundle: .module), noMatch: LocalizedStringResource("stash.panel.noMatch", defaultValue: "No matching stashes", bundle: .module), filterPlaceholder: LocalizedStringResource("stash.panel.filter", defaultValue: "Filter stashes", bundle: .module), actions: actions, onSelect: { [weak controller] id in controller?.history.navigate(to: ObjectName(id)) }, onActivate: { [weak controller] id in controller?.showStashDiff(ObjectName(id)) })
    }
}
