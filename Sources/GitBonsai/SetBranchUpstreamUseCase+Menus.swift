import Foundation
import GitBonsaiCore
import GitEngine

extension SetBranchUpstreamUseCase: BranchMenuContributing {
    func sections(for menu: BranchMenuContext) -> MenuSections {
        let ref = menu.ref
        guard ref.kind == .branch else { return MenuSections() }
        let hasUpstream = menu.snapshot.refs.branch(ref)?.upstream != nil
        let title = hasUpstream ? LocalizedStringResource("branch.menu.changeUpstream", defaultValue: "Change Upstream…", bundle: .module) : LocalizedStringResource("branch.menu.setUpstream", defaultValue: "Set Upstream…", bundle: .module)
        return MenuSections(change: [MenuEntry(title) { [weak self] in self?.setUpstream(of: ref) }])
    }
}
