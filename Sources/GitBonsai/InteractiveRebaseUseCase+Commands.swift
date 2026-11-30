import Foundation
import GitEngine

extension InteractiveRebaseUseCase: CommandProvider {
    func commands(_ state: RepositoryCommandState) -> [Command] {
        [Command(.rebaseInteractive, context: state.branch?.shortName, blocker: CommandRules.rebaseInteractive(state), action: .choose(placeholder: LocalizedStringResource("rebase.command.ontoPlaceholder", defaultValue: "Rebase onto branch or tag", bundle: .module)) { [weak self] in self?.targetChoices() ?? [] })]
    }

    /// Branches and tags to rebase the current branch onto, with the base the commit menu would detect.
    /// A target on the branch's own line rebases in place; one that is not loaded in the history yet cannot open the sheet.
    private func targetChoices() -> [Command] {
        guard let branch = viewModel.currentBranch else { return [] }
        return viewModel.snapshot.refs.commits.compactMap { ref, target -> Command? in
            let glyph: Glyph
            if ref.kind == .branch, ref != branch { glyph = .localBranch(checkedOutIn: viewModel.snapshot.worktreesByBranch[ref]) }
            else if ref.kind == .remoteTrackingBranch, !ref.shortName.hasSuffix("/HEAD") { glyph = .cloud }
            else if ref.kind == .tag { glyph = .tag }
            else { return nil }
            guard let row = viewModel.history.rowIndex(of: target) else {
                return Command(id: ref.rawValue, title: .verbatim(ref.shortName), glyph: .glyph(glyph), disabledReason: LocalizedStringResource("rebase.command.notLoaded", defaultValue: "Not in the loaded history", bundle: .module)) {}
            }
            let commit = viewModel.history.commits[row]
            let inPlace = viewModel.history.isReachableFromHead(commit.id)
            let reason = inPlace ? inPlaceReason(for: commit) : nil
            return Command(id: ref.rawValue, title: .verbatim(ref.shortName), glyph: .glyph(glyph), context: commit.id.short, disabledReason: reason.map { .verbatim($0) }) { [weak self] in
                self?.openSheet(branch: branch, onto: commit, ref: ref, inPlace: inPlace)
            }
        }
    }

    private func openSheet(branch: Ref, onto commit: Commit, ref: Ref, inPlace: Bool) {
        let place = RefString(marked: ref.pill.marked)
        guard !inPlace else { return openSheet(branch: branch, onto: commit, targetName: place, detection: .plain(moving: 0)) }
        let worktree = viewModel.worktree
        let targetRef = ref.kind == .tag ? nil : ref
        Task {
            let detection = await worktree.repository.detectRebaseBase(of: branch, onto: commit.id, targetRef: targetRef)
            openSheet(branch: branch, onto: commit, targetName: place, detection: detection)
        }
    }
}
