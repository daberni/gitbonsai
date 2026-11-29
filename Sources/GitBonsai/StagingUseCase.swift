import AppKit
import GitEngine

/// Moves changes between working tree and index, discards unstaged changes after asking, shows git's message when that fails, and refreshes the tab afterwards.
@MainActor
final class StagingUseCase {
    /// The index or the working tree changed; open diffs need to read them again.
    var onChange: (() -> Void)?
    let viewModel: RepositoryViewModel
    let prompter: any Prompting
    let runner: ActionRunner

    init(context: RepositoryContext) {
        viewModel = context.model
        prompter = context.prompter
        runner = context.runner
    }

    func stage(_ paths: [String]) {
        run { try await $0.stage(paths) }
    }

    func unstage(_ paths: [String]) {
        run { try await $0.unstage(paths) }
    }

    func stage(_ hunk: DiffHunk, of file: FileDiff) {
        run { try await $0.apply(hunk, of: file, .stage) }
    }

    func unstage(_ hunk: DiffHunk, of file: FileDiff) {
        run { try await $0.apply(hunk, of: file, .unstage) }
    }

    /// Stages or unstages only the selected lines, by hunk index and line index within the hunk.
    func apply(lines: [Int: IndexSet], of file: FileDiff, in source: DiffSource, _ direction: PatchDirection) {
        run { try await $0.apply(lines: lines, of: file, in: source, direction) }
    }

    // MARK: Discarding

    /// Reverts the selected lines of an unstaged or untracked file once the user confirmed it; the index stays as it is.
    func discard(lines: [Int: IndexSet], of file: FileDiff, in source: DiffSource) {
        confirm(title: LocalizedStringResource("files.discardLines.title", defaultValue: "Discard selected Lines?", bundle: .module), names: RefString(marked: Pill.path(file.path).marked)) { [weak self] in
            self?.run(failure: Self.discardFailure) { try await $0.apply(lines: lines, of: file, in: source, .discard) }
        }
    }

    /// Reverts one hunk of an unstaged file once the user confirmed it; the only hunk of an untracked file deletes the file.
    func discard(_ hunk: DiffHunk, of file: FileDiff, untracked: Bool) {
        if untracked {
            confirmDeletion(of: file.path) { [weak self] in
                self?.run(failure: Self.discardFailure) { try await $0.apply(hunk, of: file, .discard) }
            }
            return
        }
        confirm(title: LocalizedStringResource("files.discardHunk.title", defaultValue: "Discard Hunk?", bundle: .module), names: RefString(marked: Pill.path(file.path).marked)) { [weak self] in
            self?.run(failure: Self.discardFailure) { try await $0.apply(hunk, of: file, .discard) }
        }
    }

    /// Reverts tracked files to their staged content and moves untracked ones to the Trash, once the user confirmed it; staged changes stay. Other files are left out.
    func discard(_ files: [FileSelection]) {
        let tracked = files.filter { $0.source == .unstaged }.map(\.path)
        let untracked = files.filter { $0.source == .untracked }.map(\.path)
        guard !tracked.isEmpty || !untracked.isEmpty else { return }
        let root = URL(fileURLWithPath: viewModel.worktree.path.string)
        let trash = untracked.map { root.appendingPathComponent($0) }
        let perform: () -> Void = { [weak self] in
            self?.run(failure: Self.discardFailure) { worktree in
                try await worktree.discardUnstagedChanges(tracked)
                try trash.forEach { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }
            }
        }
        let names = RefString(marked: (tracked + untracked).map { Pill.path($0).marked }.joined(separator: "\n"))
        let text = Self.discardInfo(tracked: tracked.count, untracked: untracked.count)
        let title: LocalizedStringResource = tracked.count + untracked.count == 1 ? LocalizedStringResource("files.discard.title", defaultValue: "Discard Changes?", bundle: .module) : LocalizedStringResource("files.discardSeveral.title", defaultValue: "Discard Changes to several Files?", bundle: .module)
        confirm(title: title, names: names, text: text, then: perform)
    }

    /// Says what happens to each kind of file, one sentence each: tracked ones lose their changes, untracked ones go to the Trash.
    private static func discardInfo(tracked: Int, untracked: Int) -> LocalizedStringResource {
        let trackedText = tracked == 0 ? nil : String(localized: "files.discard.infoTracked", defaultValue: "\(tracked) files lose their unstaged changes.", bundle: .module)
        let untrackedText = untracked == 0 ? nil : String(localized: "files.discard.infoUntracked", defaultValue: "\(untracked) untracked files move to the Trash.", bundle: .module)
        return .verbatim(RefString(verbatim: [trackedText, untrackedText].compactMap { $0 }.joined(separator: "\n")))
    }

    private static let discardFailure: LocalizedStringResource = LocalizedStringResource("failure.files.notDiscarded", defaultValue: "Changes not discarded", bundle: .module)

    /// Git has never seen an untracked file, so the sheet says plainly that it is gone for good.
    private func confirmDeletion(of path: String, then perform: @escaping () -> Void) {
        confirm(title: LocalizedStringResource("files.deleteUntracked.title", defaultValue: "Delete untracked File?", bundle: .module), names: RefString(marked: Pill.path(path).marked), then: perform)
    }

    /// The question comes as a sheet on the window; the destructive button is never the default, so Return does not discard, and Esc cancels too.
    private func confirm(title: LocalizedStringResource, names: RefString, text: LocalizedStringResource? = nil, then perform: @escaping () -> Void) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.setConfirmation(title, names: names, info: text)
        let discard = alert.addButton(withTitle: String(localized: "common.discard", defaultValue: "Discard", bundle: .module))
        discard.hasDestructiveAction = true
        discard.keyEquivalent = ""
        let cancel = alert.addButton(withTitle: String(localized: "common.cancel", defaultValue: "Cancel", bundle: .module))
        cancel.keyEquivalent = "\r"
        prompter.confirmDiscard(alert, then: perform)
    }

    // MARK: Running

    private func run(failure: LocalizedStringResource = LocalizedStringResource("failure.files.indexNotChanged", defaultValue: "Index not changed", bundle: .module), _ operation: @escaping @Sendable (Worktree) async throws -> Void) {
        let worktree = viewModel.worktree
        let viewModel = viewModel
        Task { [weak self] in
            do {
                try await viewModel.write(operation: "git apply --cached") { try await operation(worktree) }
            } catch {
                self?.prompter.report(error, title: failure)
            }
            await self?.viewModel.refresh(note: nil)
            self?.onChange?()
        }
    }
}
