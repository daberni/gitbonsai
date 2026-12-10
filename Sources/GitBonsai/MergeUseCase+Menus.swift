import Foundation
import GitBonsaiCore
import GitEngine

extension MergeUseCase: BranchMenuContributing {
    func sections(for menu: BranchMenuContext) -> MenuSections {
        guard let current = menu.integrationTarget else { return MenuSections() }
        let name = menu.ref
        let title = name.kind == .branch ? LocalizedStringResource("branch.menu.merge", defaultValue: "Merge \(name.pill) into \(current.pill)", bundle: .module) : LocalizedStringResource("branch.menu.mergeRemote", defaultValue: "Merge \(name.pill) into \(current.pill)", bundle: .module)
        return MenuSections(integrate: [MenuEntry(title) { [weak self] in self?.merge(name) }.movingHead])
    }
}
