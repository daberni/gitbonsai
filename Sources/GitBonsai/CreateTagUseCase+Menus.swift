import Foundation
import GitBonsaiCore
import GitEngine

extension CreateTagUseCase: BranchMenuContributing, CommitMenuContributing {
    func sections(for menu: BranchMenuContext) -> MenuSections {
        let ref = menu.ref
        guard menu.place == .sidebar else { return MenuSections() }
        return MenuSections(create: tagEntries(at: .ref(ref), subject: nil))
    }

    func sections(for row: CommitMenuContext, subject _: PillRef?) -> MenuSections {
        let commit = row.commit
        return MenuSections(create: tagEntries(at: .commit(commit.id), subject: commit.subject))
    }

    private func tagEntries(at target: Target, subject: String?) -> [MenuEntry] {
        [
            MenuEntry(LocalizedStringResource("commit.menu.createTag", defaultValue: "Create Tag…", bundle: .module)) { [weak self] in self?.createTag(at: target, subject: subject, annotated: false) },
            MenuEntry(LocalizedStringResource("commit.menu.createAnnotatedTag", defaultValue: "Create annotated Tag…", bundle: .module)) { [weak self] in self?.createTag(at: target, subject: subject, annotated: true) },
        ]
    }
}
