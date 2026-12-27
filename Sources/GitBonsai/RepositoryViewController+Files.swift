import Foundation
import GitBonsaiCore
import GitEngine

/// What the file menu asks and tells in this tab: the texts, shown through the tab's prompter.
extension RepositoryViewController: RestoreFilesDelegate, RevertFileChangesDelegate, IgnoreFilesDelegate {
    func restoreFilesShouldOverwrite(_ files: [RestoreSource]) async -> Bool {
        let groups = files.map { Pill.paths($0.paths, separator: "\n") + "\n← " + $0.revision.pill.marked }
        let names = RefString(marked: groups.joined(separator: "\n"))
        let title = files.count == 1 && files.first?.paths.count == 1 ? LocalizedStringResource("files.restore.title", defaultValue: "Restore File?", bundle: .module) : LocalizedStringResource("files.restoreSeveral.title", defaultValue: "Restore Files?", bundle: .module)
        return await prompter.confirm(.question(title, names: names, confirm: LocalizedStringResource("files.restore.confirm", defaultValue: "Restore", bundle: .module), protectsReturn: true)).isConfirmed
    }

    func reportOpenInEditorError(_ error: Error) {
        prompter.report(error, title: LocalizedStringResource("failure.file.notOpened", defaultValue: "Couldn’t Open File", bundle: .module))
    }

    func restoreFilesDidFail(_ error: Error) {
        prompter.report(error, title: LocalizedStringResource("failure.file.notRestored", defaultValue: "Couldn’t Restore File", bundle: .module))
    }

    func revertFileChangesDidFail(_ failure: ActionRunner.Failure) {
        report(failure, title: LocalizedStringResource("failure.file.notReverted", defaultValue: "Couldn’t Revert Changes", bundle: .module))
    }

    func ignoreFilesDidFail(_ failure: ActionRunner.Failure) {
        report(failure, title: LocalizedStringResource("failure.files.notIgnored", defaultValue: "Couldn’t Ignore Files", bundle: .module))
    }

    func filesDidChange() {
        reloadDiffs()
        refreshWorkingDirectoryCounts()
    }
}
