import Foundation
import GitBonsaiCore
import GitEngine

extension ResetUseCase: CommitMenuContributing {
    func sections(for row: CommitMenuContext, subject _: PillRef?) -> MenuSections {
        guard let branch = row.state.currentBranch, !row.isHead else { return MenuSections() }
        let commit = row.commit
        let entries = [
            MenuEntry(LocalizedStringResource("commit.menu.resetSoft", defaultValue: "Soft – keep changes staged", bundle: .module)) { [weak self] in self?.reset(branch, to: commit, mode: .soft) },
            MenuEntry(LocalizedStringResource("commit.menu.resetMixed", defaultValue: "Mixed – keep changes in working directory", bundle: .module)) { [weak self] in self?.reset(branch, to: commit, mode: .mixed) },
            MenuEntry(LocalizedStringResource("commit.menu.resetHard", defaultValue: "Hard – discard changes…", bundle: .module)) { [weak self] in self?.reset(branch, to: commit, mode: .hard) },
        ]
        return MenuSections(integrate: [MenuEntry(LocalizedStringResource("commit.menu.reset", defaultValue: "Reset \(branch.pill) to here", bundle: .module), submenu: [entries]).movingHead])
    }
}
