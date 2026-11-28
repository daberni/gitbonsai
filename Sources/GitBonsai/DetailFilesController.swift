import AppKit
import GitEngine

/// The file sections of the detail panel: Unstaged, Staged and Conflicts of the working directory, the files of a commit or stash with their stats line, and the list a comparison fills.
/// It owns the file list and its loading, keeps the chosen files across redraws and passes the list's actions on; `DetailView` only places its views.
@MainActor
final class DetailFilesController {
    private typealias M = Theme.Detail

    /// The chosen files changed; the history pane shows their diffs, or the graph again when none is left.
    var onSelectFiles: (([FileSelection]) -> Void)?
    var onStage: (([String]) -> Void)?
    var onUnstage: (([String]) -> Void)?
    /// The menu of the Conflicts section's "Resolve all": every open conflict at once.
    var resolveAllMenu: (() -> NSMenu)?
    /// Discard the unstaged changes of files, or delete them when they are untracked.
    var onDiscard: (([FileSelection]) -> Void)?
    /// "Discard all" of the Unstaged header's link.
    var onDiscardAll: ((StagingUseCase.DiscardScope) -> Void)?
    /// The entries of the context menu for the files it acts on.
    var fileMenuItems: (([FileRowView.Model]) -> [NSMenuItem])?
    /// Kept across redraws of the same commit or working directory, cleared otherwise.
    var selectedFiles: [FileSelection] = [] { didSet { list?.selection = selectedFiles } }

    /// The list shown now, nil while the panel shows no files.
    private(set) var list: FileListView?
    /// The file section of the commit shown last. The next commit keeps it on screen until its own files and stats are known and replace both at once.
    private(set) var commitSection: CommitSection?
    private var loadTask: Task<Void, Never>?
    private var loadingNoteTask: Task<Void, Never>?
    /// When the shown file list stopped matching the selection; quick stepping through the history does not push the loading note further out.
    private var filesOutdatedSince = ContinuousClock.now

    struct CommitSection {
        let commitID: ObjectID
        let header: NSTextField
        let list: FileListView
    }

    /// The panel is rebuilt: loads stop and the list is forgotten.
    func reset() {
        loadTask?.cancel()
        loadingNoteTask?.cancel()
        commitSection = nil
        list = nil
    }

    func makeList() -> FileListView {
        let list = FileListView()
        list.selection = selectedFiles
        list.onSelect = { [weak self] files in
            self?.selectedFiles = files
            self?.onSelectFiles?(files)
        }
        list.onAction = { [weak self] files, action in
            switch action {
            case .stage: self?.onStage?(files.map(\.path))
            case .unstage: self?.onUnstage?(files.map(\.path))
            case .discard: self?.onDiscard?(files)
            }
        }
        list.menuItems = { [weak self] models in self?.fileMenuItems?(models) ?? [] }
        self.list = list
        return list
    }

    // MARK: Working directory

    /// The file list appears with its line counts; an update keeps the shown list and replaces its sections once the new counts are known, in one step.
    func loadWorkingDirectory(status: RepositoryStatus, repository: Repository, into list: FileListView, isUpdate: Bool) {
        loadTask?.cancel()
        loadTask = Task {
            let counting = Task {
                async let unstagedStats = repository.workingStats(staged: false)
                async let stagedStats = repository.workingStats(staged: true)
                return ((try? await unstagedStats) ?? [:], (try? await stagedStats) ?? [:])
            }
            // Names and counts appear together; only when counting takes longer do the names show first, so a huge change set is not left blank.
            let namesFirst: Task<Void, Never>? = isUpdate ? nil : Task {
                try? await Task.sleep(for: Self.countWait)
                guard !Task.isCancelled else { return }
                list.show(self.workingDirectorySections(status, unstagedStats: [:], stagedStats: [:]))
            }
            let counted = await withTaskCancellationHandler { await counting.value } onCancel: {
                counting.cancel()
                namesFirst?.cancel()
            }
            namesFirst?.cancel()
            guard !Task.isCancelled else { return }
            list.show(self.workingDirectorySections(status, unstagedStats: counted.0, stagedStats: counted.1))
        }
    }

    /// How long a newly shown file list waits for its line counts before it shows the names alone.
    private static let countWait = Duration.milliseconds(150)

    private func workingDirectorySections(_ status: RepositoryStatus, unstagedStats: [String: DiffStat], stagedStats: [String: DiffStat]) -> [FileListView.Section] {
        let unstaged = status.unstaged
        let staged = status.staged
        let unstagedRows = unstaged.map { entry in
            entry.isUntracked
                ? FileRowView.Model(selection: FileSelection(path: entry.path, originalPath: nil, source: .untracked), letter: "?", color: Theme.inkMuted, stat: nil, note: String(localized: "files.state.untracked", defaultValue: "untracked", bundle: .module, comment: "Note on a file row: a file git does not track yet"), actions: [.stage, .discard], state: nil)
                : FileRowView.Model(selection: FileSelection(path: entry.path, originalPath: nil, source: .unstaged), letter: String(entry.worktreeState.rawValue), color: entry.worktreeState.tint, stat: unstagedStats[entry.path], note: nil, actions: [.stage, .discard], state: entry.worktreeState)
        }
        let stagedRows = staged.map { entry in
            FileRowView.Model(selection: FileSelection(path: entry.path, originalPath: entry.originalPath, source: .staged), letter: String(entry.indexState.rawValue), color: entry.indexState.tint, stat: stagedStats[entry.path], note: nil, actions: [.unstage], state: entry.indexState)
        }
        var result = [
            FileListView.Section(title: String(localized: "detail.files.unstaged", defaultValue: "Unstaged  \(unstaged.count)", bundle: .module, comment: "File list section header with its count"), rows: unstagedRows, actions: unstaged.isEmpty ? [] : [
                .init(title: String(localized: "detail.files.discardAll", defaultValue: "Discard all…", bundle: .module, comment: "Link in the Unstaged section header"), isDestructive: true) { [weak self] in self?.onDiscardAll?(.unstaged) },
                .init(title: String(localized: "detail.files.stageAll", defaultValue: "Stage all", bundle: .module, comment: "Link in the Unstaged section header")) { [weak self] in self?.onStage?(unstaged.map(\.path)) },
            ]),
            FileListView.Section(title: String(localized: "detail.files.staged", defaultValue: "Staged  \(staged.count)", bundle: .module, comment: "File list section header with its count"), rows: stagedRows, actions: staged.isEmpty ? [] : [.init(title: String(localized: "detail.files.unstageAll", defaultValue: "Unstage all", bundle: .module, comment: "Link in the Staged section header")) { [weak self] in self?.onUnstage?(staged.map(\.path)) }]),
        ]
        if status.hasConflicts {
            let conflictRows = status.conflicted.map { FileRowView.Model(selection: FileSelection(path: $0.path, originalPath: nil, source: .unstaged), letter: "U", color: Theme.persimmon, stat: nil, note: String(localized: "files.state.conflict", defaultValue: "conflict", bundle: .module, comment: "Note on a file row: the file has unresolved conflicts"), state: .unmerged) }
            result.append(FileListView.Section(title: String(localized: "detail.files.conflicts", defaultValue: "Conflicts  \(conflictRows.count)", bundle: .module, comment: "File list section header with its count"), rows: conflictRows, actions: [.init(title: String(localized: "detail.files.resolveAll", defaultValue: "Resolve all", bundle: .module, comment: "Link in the Conflicts section header; opens a menu that resolves every open conflict at once."), menu: { [weak self] in self?.resolveAllMenu?() ?? NSMenu() })]))
        }
        return result
    }

    // MARK: Commit

    /// The header and list for `commitID`: those of the commit shown before, marked stale, or new ones. The caller places them.
    func commitSection(for commitID: ObjectID, replacing previous: CommitSection?) -> CommitSection {
        let section: CommitSection
        if let previous {
            section = CommitSection(commitID: commitID, header: previous.header, list: previous.list)
            if section.list.freshness == .current {
                section.list.freshness = .stale
                filesOutdatedSince = .now
            }
            list = section.list
        } else {
            section = CommitSection(commitID: commitID, header: DetailView.makeLabel("", font: Theme.caption, color: Theme.inkMuted), list: makeList())
            filesOutdatedSince = .now
        }
        commitSection = section
        return section
    }

    /// The file list and its stats line follow together once git has answered.
    /// A stash lists its files like the working directory it was taken from, staged and unstaged.
    func loadCommit(_ commit: Commit, repository: Repository, isStash: Bool, into section: CommitSection) {
        let (filesHeader, list) = (section.header, section.list)
        loadTask = Task { [weak self] in
            let sections: [FileListView.Section]
            let all: [ChangedFile]
            if isStash {
                let changes = (try? await repository.stashChanges(of: commit)) ?? StashChanges(staged: [], unstaged: [], untracked: [], untrackedCommit: nil)
                sections = Self.stashSections(changes, of: commit)
                all = changes.staged + changes.unstaged + changes.untracked
            } else {
                all = (try? await repository.changedFiles(of: commit)) ?? []
                sections = [FileListView.Section(title: String(localized: "detail.files.title", defaultValue: "Files", bundle: .module, comment: "Section header of a file list"), rows: all.map { Self.row($0, source: .commit(commit)) })]
            }
            guard let self, !Task.isCancelled else { return }
            loadingNoteTask?.cancel()
            let total = all.compactMap(\.stat).reduce(DiffStat(added: 0, removed: 0)) { DiffStat(added: $0.added + $1.added, removed: $0.removed + $1.removed) }
            let summary = NSMutableAttributedString(string: String(localized: "detail.files.count", defaultValue: "\(all.count) files", bundle: .module) + " · ", attributes: [.font: Theme.caption, .foregroundColor: Theme.inkMuted])
            summary.append(FileRowView.statText(total))
            filesHeader.attributedStringValue = summary
            list.show(sections)
        }
        // A quick answer swaps the lists without anything in between; a slow one gets a note in place, at the old height.
        let deadline = filesOutdatedSince + M.loadingDelay
        loadingNoteTask = Task {
            try? await Task.sleep(until: deadline, clock: .continuous)
            guard !Task.isCancelled else { return }
            filesHeader.stringValue = String(localized: "detail.files.loading", defaultValue: "Loading files…", bundle: .module)
            list.freshness = .loading
        }
    }

    private static func row(_ file: ChangedFile, source: DiffSource) -> FileRowView.Model {
        FileRowView.Model(selection: FileSelection(path: file.path, originalPath: file.originalPath, source: source), letter: String(file.state.rawValue), color: file.state.tint, stat: file.stat, note: file.stat == nil && file.state != .deleted ? String(localized: "detail.files.binary", defaultValue: "binary", bundle: .module, comment: "Note on a file row: a binary file without line counts") : nil, state: file.state)
    }

    /// The areas of the working directory in its order: the working tree's changes with the untracked files, then the index. Files are only looked at, not staged.
    private static func stashSections(_ changes: StashChanges, of stash: Commit) -> [FileListView.Section] {
        let base = stash.parents[0]
        let index = stash.parents.count > 1 ? stash.parents[1] : base
        var unstaged = changes.unstaged.map { row($0, source: .revisions(base: index, target: stash.id)) }
        if let untrackedCommit = changes.untrackedCommit {
            unstaged += changes.untracked.map { file in
                FileRowView.Model(selection: FileSelection(path: file.path, originalPath: nil, source: .added(commit: untrackedCommit)), letter: "?", color: Theme.inkMuted, stat: file.stat, note: String(localized: "files.state.untracked", defaultValue: "untracked", bundle: .module, comment: "Note on a file row: a file git does not track yet"), state: nil)
            }
        }
        let staged = changes.staged.map { row($0, source: .revisions(base: base, target: index)) }
        return [
            FileListView.Section(title: String(localized: "detail.files.unstaged", defaultValue: "Unstaged  \(unstaged.count)", bundle: .module, comment: "File list section header with its count"), rows: unstaged),
            FileListView.Section(title: String(localized: "detail.files.staged", defaultValue: "Staged  \(staged.count)", bundle: .module, comment: "File list section header with its count"), rows: staged),
        ]
    }
}
