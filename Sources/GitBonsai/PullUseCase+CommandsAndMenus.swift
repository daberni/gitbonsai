import Foundation
import GitBonsaiCore
import GitEngine

/// Pull entries for the checked-out branch.
extension PullUseCase: CommandProvider {
    /// The three modes, the default marked and first; every mode carries local changes. Without an upstream the Pull button is disabled and its menu stays empty.
    func toolbarMenu(_ state: CommandRules.State) -> [[MenuEntry]] {
        guard let branch = self.state.currentBranch, let upstream = self.state.currentBranchState?.upstream else { return [] }
        let defaultMode = self.state.snapshot.defaultPullMode
        let header = MenuEntry.header(LocalizedStringResource("pull.menu.header", defaultValue: "Pull \(upstream.trackingBranch.pill) into \(branch.pill)", bundle: .module))
        let modes = [defaultMode] + PullMode.allCases.filter { $0 != defaultMode }
        let entries = modes.map { mode in
            var entry = pullEntry(Self.title(of: mode), PullVariant(mode: mode))
            entry.disabledReason = CommandRules.pull(state)?.reason.text
            if mode == defaultMode { entry.marker = String(localized: "common.default", defaultValue: "Default", bundle: .module, comment: "Marks the default app in the list of editors or terminals.") }
            return entry
        }
        return [[header] + entries]
    }

    private static func title(of mode: PullMode) -> LocalizedStringResource {
        switch mode {
        case .fastForwardOnly: LocalizedStringResource("pull.menu.fastForwardOnly", defaultValue: "Fast-Forward only", bundle: .module)
        case .merge: LocalizedStringResource("pull.mode.merge", defaultValue: "Merge", bundle: .module, comment: "Pull mode.")
        case .rebase: LocalizedStringResource("pull.mode.rebase", defaultValue: "Rebase", bundle: .module, comment: "Pull mode.")
        }
    }

    private func pullEntry(_ title: LocalizedStringResource, _ variant: PullVariant) -> MenuEntry {
        var entry = MenuEntry(title, action: action(for: variant))
        entry.toolTip = variant.commandLine
        return entry
    }

    // MARK: Commands

    /// Pull with the configured mode first, then the other modes, as in the Pull button's menu; every one carries local changes. Without upstream they show the reason; the upstream is set from the branch's menu or by the first push.
    func commands(_ state: CommandRules.State) -> [Command] {
        let blocker = CommandRules.pull(state)
        let context = state.upstream
        // The mode is taken now, so the title and what runs always agree.
        let standard = self.state.snapshot.defaultPullMode
        let standardContext = context.map { "\($0) · \(Self.label(of: standard))" }
        var commands = [Command(.pull, context: standardContext, blocker: blocker, action: .run(action(for: PullVariant(mode: standard))))]
        for mode in PullMode.allCases where mode != standard {
            commands.append(Command(id: "pull.\(mode)", title: Self.commandTitle(of: mode), glyph: .symbol("arrow.down"), context: context, blocker: blocker, action: .run(action(for: PullVariant(mode: mode)))))
        }
        return commands
    }

    private func action(for variant: PullVariant) -> @MainActor () -> Void {
        { [weak self] in
            guard let self else { return }
            Task { await invoke(variant) }
        }
    }

    private static func label(of mode: PullMode) -> String {
        switch mode {
        case .fastForwardOnly: String(localized: "pull.mode.fastForward", defaultValue: "Fast-Forward", bundle: .module, comment: "Pull mode.")
        case .merge: String(localized: "pull.mode.merge", defaultValue: "Merge", bundle: .module, comment: "Pull mode.")
        case .rebase: String(localized: "pull.mode.rebase", defaultValue: "Rebase", bundle: .module, comment: "Pull mode.")
        }
    }

    private static func commandTitle(of mode: PullMode) -> LocalizedStringResource {
        switch mode {
        case .fastForwardOnly: LocalizedStringResource("pull.command.fastForward", defaultValue: "Pull with fast-forward", bundle: .module)
        case .merge: LocalizedStringResource("pull.command.merge", defaultValue: "Pull with merge", bundle: .module)
        case .rebase: LocalizedStringResource("pull.command.rebase", defaultValue: "Pull with rebase", bundle: .module)
        }
    }
}

/// Pull entries for an explicitly selected branch.
extension PullUseCase: BranchMenuContributing {
    /// A remote branch can be pulled into each local branch that tracks it.
    func sections(for menu: BranchMenuContext) -> MenuSections {
        let ref = menu.ref
        let refs = menu.snapshot.refs
        let targets: [Branch]
        if ref.kind == .branch {
            guard let branch = refs.branch(ref), branch.upstream != nil else { return MenuSections() }
            targets = [branch]
        } else {
            guard menu.remote != nil, !menu.sharesLocalPill else { return MenuSections() }
            targets = refs.branches.filter { $0.upstream?.trackingBranch == ref }
        }
        let blocker = CommandRules.pullBranch(menu.state.commandState)
        return MenuSections(sync: targets.map { entry(for: $0.ref, blocker: blocker).movingHead })
    }

    private func entry(for ref: Ref, blocker: CommandRules.Blocker?) -> MenuEntry {
        return MenuEntry.action(LocalizedStringResource("branch.menu.pull", defaultValue: "Pull \(ref.pill)", bundle: .module), disabledBecause: blocker?.reason.text) { [weak self] in
            guard let self else { return }
            Task { await pullBranch(ref) }
        }
    }
}
