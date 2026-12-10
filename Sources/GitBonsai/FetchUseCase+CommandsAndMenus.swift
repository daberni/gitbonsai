import Foundation
import GitBonsaiCore
import GitEngine

extension FetchUseCase: CommandProvider {
    private func options(for remotes: [Remote]) -> [[(spec: CommandSpec, variant: FetchVariant)]] {
        let each = remotes.flatMap { remote in
            let fetch = CommandSpec(id: "fetch.remote.\(remote)", title: LocalizedStringResource("fetch.action.remote", defaultValue: "Fetch \(remote.pill)", bundle: .module), keywords: CommandSpec.fetchAll.keywords, glyph: .glyph(.cloud))
            let prune = CommandSpec(id: "fetch.prune.\(remote)", title: LocalizedStringResource("fetch.action.remotePrune", defaultValue: "Fetch \(remote.pill) and Prune deleted Branches", bundle: .module), keywords: LocalizedStringResource("command.fetchPrune.keywords", defaultValue: "fetch, prune, clean up", bundle: .module), glyph: .glyph(.cloud))
            return [(fetch, FetchVariant.remote(remote, prune: false)), (prune, .remote(remote, prune: true))]
        }
        return [[(.fetchAll, .allRemotes)], each, [(.fetchTags, .tags)]]
    }

    func commands(_ state: CommandRules.State) -> [Command] {
        let blocker = CommandRules.fetch(state)
        return options(for: state.remotes).joined().map { spec, variant in
            let context: String? = if case .remote(let remote, _) = variant { remote.name } else { nil }
            return Command(spec, context: context, blocker: blocker, action: .run { [weak self] in self?.run(variant) })
        }
    }

    func toolbarMenu(_ state: CommandRules.State) -> [[MenuEntry]] {
        options(for: state.remotes).map { group in group.map { menuEntry($0.spec, $0.variant, state) } }
    }

    /// The fetches of one remote, with and without pruning, as the toolbar menu lists them.
    func remoteMenu(_ remote: Remote, _ state: CommandRules.State) -> [MenuEntry] {
        options(for: [remote])[1].map { menuEntry($0.spec, $0.variant, state) }
    }

    private func menuEntry(_ spec: CommandSpec, _ variant: FetchVariant, _ state: CommandRules.State) -> MenuEntry {
        var entry = MenuEntry(spec.title) { [weak self] in self?.run(variant) }
        entry.toolTip = variant.commandLine
        entry.disabledReason = CommandRules.fetch(state)?.reason.text
        return entry
    }
}
