import Foundation
import GitBonsaiCore
import GitEngine

extension SavePatchUseCase: CommitMenuContributing {
    func sections(for row: CommitMenuContext, subject _: PillRef?) -> MenuSections {
        let commit = row.commit
        // A merge has no patch of its own.
        guard commit.parents.count <= 1 else { return MenuSections() }
        return MenuSections(copy: [MenuEntry(LocalizedStringResource("commit.menu.savePatch", defaultValue: "Save Patch…", bundle: .module)) { [weak self] in self?.savePatch(commit) }])
    }
}
