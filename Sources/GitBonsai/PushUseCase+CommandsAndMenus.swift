import Foundation
import GitBonsaiCore
import GitEngine

extension PushUseCase: CommandProvider, BranchMenuContributing {
    /// Push to the upstream, or the first push that sets one; then the tags for each remote.
    func commands(_ state: CommandRules.State) -> [Command] {
        let known: String? = if case .toUpstream(_, let upstream) = offeredForCurrent { upstream.trackingBranch.shortName } else { nil }
        let pushContext = known ?? state.upstream ?? (state.branch == nil ? nil : String(localized: "pull.command.setUpstream", defaultValue: "Set upstream", bundle: .module, comment: "Command bar context of Push for a branch without upstream."))
        var commands = [Command(.push, context: pushContext, blocker: CommandRules.push(state), action: .run { [weak self] in self?.pushCurrent() })]
        let tagRemotes = state.remotes.isEmpty ? [nil] : state.remotes.map(Optional.some)
        for remote in tagRemotes {
            commands.append(Command(id: "push.tags.\(remote?.name ?? "")", title: LocalizedStringResource("push.command.tags", defaultValue: "Push Tags", bundle: .module), keywords: Command.searchWords(LocalizedStringResource("command.push.keywords", defaultValue: "push, upload, publish", bundle: .module)), glyph: .glyph(.tag), context: remote?.name, blocker: CommandRules.pushToRemote(state), action: .run(pushTagsAction(to: remote))))
        }
        return commands
    }

    func sections(for menu: BranchMenuContext) -> MenuSections {
        let ref = menu.ref
        guard var entry = entry(for: ref) else { return MenuSections() }
        entry.disabledReason = CommandRules.pushToRemote(menu.state.commandState)?.reason.text
        return MenuSections(sync: [entry])
    }

    /// Pushing the branch to its upstream, or the first push that sets one; then the tags for each remote.
    func toolbarMenu(_ state: CommandRules.State) -> [[MenuEntry]] {
        var branchEntry: MenuEntry
        switch offeredForCurrent {
        case .toUpstream(let branch, let upstream):
            branchEntry = MenuEntry(LocalizedStringResource("push.menu.branch", defaultValue: "Push \(branch.pill) to \(upstream.trackingBranch.pill)", bundle: .module)) { [weak self] in self?.push(branch, to: upstream) }
            branchEntry.toolTip = PushUseCase.variant(branch, to: upstream).commandLine
        case .first(let branch):
            branchEntry = MenuEntry(branch.map { name -> LocalizedStringResource in LocalizedStringResource("push.menu.setUpstream", defaultValue: "Push \(name.pill) and Set Upstream…", bundle: .module) } ?? LocalizedStringResource("push.menu.headSetUpstream", defaultValue: "Push HEAD and Set Upstream…", bundle: .module)) { [weak self] in self?.firstPush() }
        }
        branchEntry.disabledReason = CommandRules.push(state)?.reason.text
        let tags = remotes.map { remote in
            var entry = MenuEntry(LocalizedStringResource("push.menu.tags", defaultValue: "Push Tags to \(remote.pill)", bundle: .module), action: pushTagsAction(to: remote))
            entry.disabledReason = CommandRules.pushToRemote(state)?.reason.text
            entry.toolTip = PushVariant.tags(remote: remote).commandLine
            return entry
        }
        return [[branchEntry], tags]
    }

    /// "Push <branch>" to its upstream for a local branch with an upstream on a known remote, "Push <branch>…" with the first-push sheet for one without upstream, nil for anything else. A rejected push offers the same ways out as the toolbar's.
    private func entry(for ref: Ref) -> MenuEntry? {
        let name = ref
        guard let offered = push(offeredFor: ref) else { return nil }
        guard case .toUpstream(let upstream) = offered else {
            var entry = MenuEntry(LocalizedStringResource("branch.menu.pushSetUpstream", defaultValue: "Push \(name.pill)…", bundle: .module)) { [weak self] in self?.firstPush(of: name) }
            entry.toolTip = "git push -u"
            return entry
        }
        return MenuEntry(LocalizedStringResource("branch.menu.push", defaultValue: "Push \(name.pill)", bundle: .module)) { [weak self] in
            self?.push(name, to: upstream)
        }
    }

    private func pushTagsAction(to remote: Remote?) -> @MainActor () -> Void {
        { [weak self] in
            guard let remote else { return }
            self?.pushTags(to: remote)
        }
    }
}
