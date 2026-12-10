import AppKit
import GitBonsaiCore
import GitEngine

/// What staging and discarding ask and tell in this tab: the texts, shown through the tab's prompter.
extension RepositoryViewController: StagingDelegate {
    func stagingShouldDiscard(_ target: StagingUseCase.DiscardTarget) async -> Bool {
        let title: LocalizedStringResource
        let paths: [String]
        var info: RefString?
        switch target {
        case .lines(let path):
            title = LocalizedStringResource("files.discardLines.title", defaultValue: "Discard selected Lines?", bundle: .module)
            paths = [path]
        case .hunk(let path):
            title = LocalizedStringResource("files.discardHunk.title", defaultValue: "Discard Hunk?", bundle: .module)
            paths = [path]
        case .files(let tracked, let untracked):
            paths = tracked + untracked
            title = paths.count == 1
                ? LocalizedStringResource("files.discard.title", defaultValue: "Discard Changes?", bundle: .module)
                : LocalizedStringResource("files.discardSeveral.title", defaultValue: "Discard Changes to several Files?", bundle: .module)
            let trackedText = tracked.isEmpty ? nil : String(localized: "files.discard.infoTracked", defaultValue: "\(tracked.count) files lose their unstaged changes.", bundle: .module)
            let untrackedText = untracked.isEmpty ? nil : String(localized: "files.discard.infoUntracked", defaultValue: "\(untracked.count) untracked files will be removed.", bundle: .module)
            info = RefString(verbatim: [trackedText, untrackedText].compactMap { $0 }.joined(separator: "\n"))
        }

        let names = RefString(marked: paths.map { Pill.path($0).marked }.joined(separator: "\n"))
        let confirm = LocalizedStringResource("common.discard", defaultValue: "Discard", bundle: .module)
        let question = Confirmation<Bool>.question(title, names: names, info: info, confirm: confirm, protectsReturn: true)
        return await prompter.confirm(question).isConfirmed
    }

    func stagingDiscardAllChoice(_ scope: StagingUseCase.DiscardScope, files count: Int, untracked: Int) async -> StagingUseCase.DiscardAllChoice? {
        if count == 0 {
            let title = LocalizedStringResource("files.discardAll.removeUntracked", defaultValue: "Remove \(untracked) untracked files?", bundle: .module)
            let remove = LocalizedStringResource("common.remove", defaultValue: "Remove", bundle: .module)
            let answer = await prompter.confirm(.question(title, confirm: remove, protectsReturn: true))
            return answer.isConfirmed ? .includingUntracked : nil
        }
        let title = scope == .everything ? LocalizedStringResource("files.discardAll.title", defaultValue: "Discard all Changes?", bundle: .module) : LocalizedStringResource("files.discardUnstaged.title", defaultValue: "Discard all unstaged Changes?", bundle: .module)
        let info = scope == .everything ? LocalizedStringResource("files.discardAll.info", defaultValue: "Staged and unstaged changes to \(count) files are lost.", bundle: .module) : LocalizedStringResource("files.discardUnstaged.info", defaultValue: "Unstaged changes to \(count) files are lost; staged changes stay.", bundle: .module)
        let includeUntracked = untracked == 0 ? nil : Confirmation<Bool>.Option(title: String(localized: "files.discardAll.includeUntracked", defaultValue: "Also remove \(untracked) untracked files", bundle: .module))
        let discard = Confirmation.Button(title: String(localized: "common.discard", defaultValue: "Discard", bundle: .module), choice: true, isDestructive: true)
        let answer = await prompter.confirm(Confirmation(title: title, info: info, buttons: [discard, .cancel], returnKey: .cancel, option: includeUntracked))
        guard answer.isConfirmed else { return nil }
        return answer.isOptionChecked ? .includingUntracked : .tracked
    }

    func stagingDidFail(_ operation: StagingUseCase.Operation, _ failure: ActionRunner.Failure) {
        let title: LocalizedStringResource = switch operation {
        case .changeIndex: LocalizedStringResource("failure.files.indexNotChanged", defaultValue: "Index not changed", bundle: .module)
        case .discard: LocalizedStringResource("failure.files.notDiscarded", defaultValue: "Changes not discarded", bundle: .module)
        }
        report(failure, title: title)
    }
}

extension RepositoryViewController {
    /// After Space or ⌘⌫ in the file list succeeded, the file that took the acted-on files' place is selected, so the keys can go on with the next file.
    func keepFileListPlace() -> @MainActor (UseCaseOutcome) -> Void {
        let following = detail.files.fileFollowingFocusedFiles
        return { [weak self] outcome in
            guard outcome == .succeeded, let following else { return }
            self?.detail.files.choose(following)
        }
    }
}
