import Foundation
import GitBonsaiCore
import GitEngine

extension RebaseOntoUseCase: BranchMenuContributing, CommitMenuContributing {
    func sections(for menu: BranchMenuContext) -> MenuSections {
        guard menu.place == .sidebar, let current = menu.integrationTarget else { return MenuSections() }
        let name = menu.ref
        let title = name.kind == .branch ? LocalizedStringResource("branch.menu.rebase", defaultValue: "Rebase \(current.pill) onto \(name.pill)", bundle: .module) : LocalizedStringResource("branch.menu.rebaseRemote", defaultValue: "Rebase \(current.pill) onto \(name.pill)", bundle: .module)
        return MenuSections(integrate: [MenuEntry(title) { [weak self] in self?.rebase(current, onto: name) }.movingHead])
    }

    /// Nothing on a descendant of HEAD: the rebase would only fast-forward, which the menu's Fast-Forward entry offers.
    /// Off the branch: the one-click rebase and the interactive sheet, both waiting for the base detection that starts when the menu opens.
    func sections(for row: CommitMenuContext, subject: PillRef?) -> MenuSections {
        let commit = row.commit
        guard let branch = row.state.currentBranch, let offer = offer(for: commit) else { return MenuSections() }
        let namedRef: Ref?
        switch subject {
        case .branch(let name):
            let (local, remotes) = row.branches(named: name)
            namedRef = local ?? (remotes.count == 1 ? remotes.first : nil)
        case .tag(let name): namedRef = .tag(name)
        case .detachedHead, .worktree, .other: namedRef = nil
        case nil: namedRef = row.snapshot.preferredRef(at: commit.id)
        }
        let place = namedRef.map { RefString($0) }
        let name = branch.pill.marked
        let interactiveTitle: LocalizedStringResource = if let place { LocalizedStringResource("rebase.onto.interactive", defaultValue: "Rebase \(name) interactively onto \(place.marked)…", bundle: .module) } else { LocalizedStringResource("rebase.onto.interactiveHere", defaultValue: "Rebase \(name) interactively onto this Commit…", bundle: .module) }
        switch offer {
        case .inPlace(let blocker):
            if let blocker { return MenuSections(integrate: [.action(interactiveTitle, disabledBecause: blocker.reason) {}]) }
            return MenuSections(integrate: [MenuEntry(interactiveTitle) { [weak self] in self?.interactive.planRebase(branch: branch, onto: commit, namedRef: namedRef, detection: .plain(moving: 0)) }.movingHead])
        case .onto:
            let targetRef = namedRef?.kind == .tag ? nil : namedRef
            let detection = detectBase(of: branch, onto: commit, targetRef: targetRef)
            let title: LocalizedStringResource = if let place { LocalizedStringResource("rebase.onto.title", defaultValue: "Rebase \(name) onto \(place.marked)", bundle: .module) } else { LocalizedStringResource("rebase.onto.titleHere", defaultValue: "Rebase \(name) onto this Commit", bundle: .module) }
            let oneClick = MenuEntry(title) { [weak self] in
                Task { await self?.rebase(branch, onto: commit.id, targetRef: targetRef, detection: detection.value) }
            }
            let sheet = MenuEntry(interactiveTitle) { [weak self] in
                Task {
                    let result = await detection.value
                    self?.interactive.planRebase(branch: branch, onto: commit, namedRef: namedRef, detection: result)
                }
            }
            return MenuSections(integrate: [oneClick.movingHead, sheet.movingHead])
        }
    }
}
