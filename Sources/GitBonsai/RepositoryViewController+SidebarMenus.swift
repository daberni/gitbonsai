import GitBonsaiCore

/// The sidebar's context menus, and the guard they share with the history's for entries that move HEAD.
extension RepositoryViewController {
    func sidebarMenu(for subject: SidebarMenuSubject) -> [[MenuEntry]] {
        switch subject {
        case .branch(let ref): menuGuardingHeadMoves(branchMenuSections(ref, in: .sidebar).groups)
        case .worktree(let info, let isCurrent): menuGuardingHeadMoves(worktreeMenuSections(info.worktree, isShown: isCurrent).groups)
        case .remote(let remote): remoteMenu(remote)
        }
    }

    func menuGuardingHeadMoves(_ groups: [[MenuEntry]]) -> [[MenuEntry]] {
        let reason = CommandRules.movingHead(operation: viewModel.state.operationProgress?.kind)?.reason.text
        return MenuEntry.blockingHeadMoves(groups, because: reason)
    }
}
