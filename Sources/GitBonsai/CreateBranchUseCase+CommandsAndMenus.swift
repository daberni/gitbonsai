import Foundation
import GitBonsaiCore
import GitEngine

extension CreateBranchUseCase: CommandProvider, BranchMenuContributing, CommitMenuContributing {
    func commands(_ state: CommandRules.State) -> [Command] {
        [Command(.newBranch, blocker: CommandRules.newBranch(head: state.headSHA), action: .run { [weak self] in self?.delegate?.showBranchCreation(from: nil) })]
    }

    func sections(for menu: BranchMenuContext) -> MenuSections {
        guard menu.place == .sidebar else { return MenuSections() }
        return creationSection(start: .ref(menu.ref))
    }

    func sections(for row: CommitMenuContext, subject _: PillRef?) -> MenuSections {
        creationSection(start: .commit(row.commit))
    }

    private func creationSection(start: CreationStart) -> MenuSections {
        MenuSections(create: [creationEntry(start: start)])
    }

    func creationEntry(start: CreationStart) -> MenuEntry {
        MenuEntry(LocalizedStringResource("commit.menu.createBranch", defaultValue: "Create Branch…", bundle: .module)) { [weak self] in self?.delegate?.showBranchCreation(from: start) }
    }
}
