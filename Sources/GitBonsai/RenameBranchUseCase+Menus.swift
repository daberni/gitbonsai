import Foundation
import GitBonsaiCore
import GitEngine

extension RenameBranchUseCase: BranchMenuContributing {
    func sections(for menu: BranchMenuContext) -> MenuSections {
        let ref = menu.ref
        guard ref.kind == .branch else { return MenuSections() }
        let entry = MenuEntry(LocalizedStringResource("branch.menu.rename", defaultValue: "Rename…", bundle: .module)) { [weak self] in self?.rename(ref) }
        return MenuSections(change: [entry])
    }
}
