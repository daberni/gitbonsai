import GitBonsaiCore
import AppKit
import GitEngine

/// The file sections of the detail panel: Unstaged, Staged and Conflicts of the working directory, the files of a commit or stash with their stats line, and the list a comparison fills.
/// It owns the file list and its loading, keeps the chosen files across redraws and passes the list's actions on; `DetailView` only places its views.
@MainActor
final class DetailFilesController {
    private typealias M = Theme.Detail

    /// The chosen files changed; the history pane shows their diffs, or the graph again when none is left.
    var onSelectFiles: (([FileSelection]) -> Void)?
    /// The files of a merge were replaced by those of its other base; an open diff follows its file.
    var onFilesReplaced: (([FileRowView.Model]) -> Void)?
    var onStage: (([String]) -> Void)?
    var onUnstage: (([FileSelection]) -> Void)?
    /// Space in the list: stage or unstage the selected files.
    var onToggleFiles: (() -> Void)?
    /// The menu of the Conflicts section's "Resolve all": every open conflict at once.
    var resolveAllMenu: (() -> NSMenu)?
    /// Discard the unstaged changes of files, or delete them when they are untracked.
    var onDiscard: (([FileSelection]) -> Void)?
    /// "Discard all" of the Unstaged header's link.
    var onDiscardAll: ((StagingUseCase.DiscardScope) -> Void)?
    /// The entries of the context menu for the files it acts on.
    var fileMenuItems: (([FileRowView.Model]) -> [NSMenuItem])?
    /// The layout every list shows; the setting is the app's, so the switch in a list header only asks for a change.
    var layout = AppSettings.FileListLayout.flat {
        didSet {
            list?.fileLayout = layout
            summary?.layout = layout
        }
    }
    var onToggleLayout: (() -> Void)?
    /// Kept across redraws of the same commit or working directory, cleared otherwise.
    var selectedFiles: [FileSelection] = [] { didSet { list?.selection = selectedFiles } }

    /// Whether the selected file stays selected although it left the list.
    var holdsSelection = false

    var focusedFiles: [FileSelection]? {
        guard let list, FileTable.isFocused(in: list.window) else { return nil }
        return list.selection
    }

    /// The line above the list shown now, with its counts and the layout switch.
    private var summary: FileListSummary?

    func makeSummary() -> FileListSummary {
        let summary = FileListSummary()
        summary.layout = layout
        summary.onToggleLayout = { [weak self] in self?.onToggleLayout?() }
        self.summary = summary
        return summary
    }

    /// The list shown now, nil while the panel shows no files.
    private(set) var list: FileListView?
    /// The file section of the commit shown last. The next commit keeps it on screen until its own files and stats are known and replace both at once.
    private(set) var commitSection: CommitSection?
    private var model: DetailViewModel
    /// Where the model's next answer goes: the working directory's list or a commit's section.
    private var target: Target?
    /// When the shown file list stopped matching the selection; quick stepping through the history does not push the loading note further out.
    private var filesOutdatedSince = ContinuousClock.now

    struct CommitSection {
        let commitID: ObjectName
        let header: FileListSummary
        let list: FileListView
    }

    private enum Target {
        case workingDirectory(RepositoryStatus, FileListView)
        case commit(Commit, CommitSection)
    }

    init(model: DetailViewModel) {
        self.model = model
        model.onEvent = { [weak self] event in self?.handle(event) }
    }

    /// The tab shows another worktree: what loads for the old one stops.
    func use(_ newModel: DetailViewModel) {
        model.cancel()
        model.onEvent = nil
        target = nil
        model = newModel
        newModel.onEvent = { [weak self] event in self?.handle(event) }
    }

    /// The panel is rebuilt: loads stop and the list is forgotten.
    func reset() {
        model.cancel()
        target = nil
        commitSection = nil
        list = nil
        summary = nil
    }

    func makeList() -> FileListView {
        let list = FileListView()
        list.selection = selectedFiles
        list.fileLayout = layout
        list.onSelect = { [weak self] files in
            self?.selectedFiles = files
            self?.onSelectFiles?(files)
        }
        list.onAction = { [weak self] files, action in
            switch action {
            case .stage: self?.onStage?(files.map(\.path))
            case .unstage: self?.onUnstage?(files)
            case .discard: self?.onDiscard?(files)
            }
        }
        list.onToggle = { [weak self] in self?.onToggleFiles?() }
        list.menuItems = { [weak self] models in self?.fileMenuItems?(models) ?? [] }
        self.list = list
        return list
    }

    // MARK: Working directory

    /// The file list appears with its line counts; an update keeps the shown list and replaces its sections once the new counts are known, in one step.
    func loadWorkingDirectory(status: RepositoryStatus, into list: FileListView, isUpdate: Bool) {
        target = .workingDirectory(status, list)
        model.showWorkingDirectory(untracked: status.unstaged.filter(\.isUntracked).map(\.path), isUpdate: isUpdate)
    }

    private func workingDirectorySections(_ status: RepositoryStatus, unstagedStats: [String: DiffStat], stagedStats: [String: DiffStat]) -> [FileListView.Section] {
        // Untracked files sort in among the changed ones, as added files; both lists share the order.
        let unstaged = status.unstaged.sorted { $0.path < $1.path }
        let staged = status.staged.sorted { $0.path < $1.path }
        let unstagedRows = unstaged.map { entry in
            entry.isUntracked
                ? FileRowView.Model(selection: FileSelection(path: entry.path, originalPath: nil, source: .untracked), letter: String(FileState.added.rawValue), color: FileState.added.tint, stat: unstagedStats[entry.path], note: nil, actions: [.stage, .discard], state: nil)
                : FileRowView.Model(selection: FileSelection(path: entry.path, originalPath: nil, source: .unstaged), letter: String(entry.worktreeState.rawValue), color: entry.worktreeState.tint, stat: unstagedStats[entry.path], note: nil, actions: [.stage, .discard], state: entry.worktreeState)
        }
        let stagedRows = staged.map { entry in
            FileRowView.Model(selection: FileSelection(path: entry.path, originalPath: entry.originalPath, source: .staged), letter: String(entry.indexState.rawValue), color: entry.indexState.tint, stat: stagedStats[entry.path], note: nil, actions: [.unstage], state: entry.indexState)
        }
        var result: [FileListView.Section] = []
        if status.hasConflicts {
            let conflictRows = status.conflicted.map { entry in
                let note = entry.isResolved ? String(localized: "files.state.resolved", defaultValue: "resolved", bundle: .module, comment: "Note on a conflicted file row: the file on disk has no conflict left and only needs to be marked resolved") : String(localized: "files.state.conflict", defaultValue: "conflict", bundle: .module, comment: "Note on a file row: the file has unresolved conflicts")
                return FileRowView.Model(selection: FileSelection(path: entry.path, originalPath: nil, source: .unstaged), letter: "U", color: entry.isResolved ? Theme.moss : Theme.persimmon, stat: nil, note: note, state: .unmerged)
            }
            result.append(FileListView.Section(title: String(localized: "detail.files.conflicts", defaultValue: "Conflicts  \(conflictRows.count)", bundle: .module, comment: "File list section header with its count"), rows: conflictRows, actions: [.init(title: String(localized: "detail.files.resolveAll", defaultValue: "Resolve all", bundle: .module, comment: "Link in the Conflicts section header; opens a menu that resolves every open conflict at once."), menu: { [weak self] in self?.resolveAllMenu?() ?? NSMenu() })], key: "conflicts"))
        }
        result += [
            FileListView.Section(title: String(localized: "detail.files.unstaged", defaultValue: "Unstaged  \(unstaged.count)", bundle: .module, comment: "File list section header with its count"), rows: unstagedRows, actions: unstaged.isEmpty ? [] : [
                .init(title: String(localized: "detail.files.discardAll", defaultValue: "Discard all…", bundle: .module, comment: "Link in the Unstaged section header"), isDestructive: true) { [weak self] in self?.onDiscardAll?(.unstaged) },
                .init(title: String(localized: "detail.files.stageAll", defaultValue: "Stage all", bundle: .module, comment: "Link in the Unstaged section header")) { [weak self] in self?.onStage?(unstaged.map(\.path)) },
            ], key: "unstaged"),
            FileListView.Section(title: String(localized: "detail.files.staged", defaultValue: "Staged  \(staged.count)", bundle: .module, comment: "File list section header with its count"), rows: stagedRows, actions: staged.isEmpty ? [] : [.init(title: String(localized: "detail.files.unstageAll", defaultValue: "Unstage all", bundle: .module, comment: "Link in the Staged section header")) { [weak self] in self?.onUnstage?(stagedRows.map(\.selection)) }], key: "staged"),
        ]
        return result
    }

    // MARK: Commit

    /// The header and list for `commitID`: those of the commit shown before, marked stale, or new ones. The caller places them.
    func commitSection(for commitID: ObjectName, replacing previous: CommitSection?) -> CommitSection {
        let section: CommitSection
        if let previous {
            section = CommitSection(commitID: commitID, header: previous.header, list: previous.list)
            summary = previous.header
            markOutdated(section.list)
            list = section.list
        } else {
            section = CommitSection(commitID: commitID, header: makeSummary(), list: makeList())
            filesOutdatedSince = .now
        }
        commitSection = section
        return section
    }

    private func markOutdated(_ list: FileListView) {
        guard list.freshness == .current else { return }
        list.freshness = .stale
        filesOutdatedSince = .now
    }

    /// The shown merge is compared with `base` from now on.
    func compareMerge(with base: CommitBase) {
        guard case .commit(let commit, let section) = target else { return }
        model.setBase(base, of: commit)
        markOutdated(section.list)
        loadCommit(commit, isStash: false, into: section)
    }

    /// The file list and its stats line follow together once git has answered.
    /// A stash lists its files like the working directory it was taken from, staged and unstaged.
    func loadCommit(_ commit: Commit, isStash: Bool, into section: CommitSection) {
        target = .commit(commit, section)
        // A quick answer swaps the lists without anything in between; a slow one gets a note in place, at the old height.
        model.showCommit(commit, isStash: isStash, slowAfter: filesOutdatedSince + M.loadingDelay)
    }

    private func handle(_ event: DetailViewModel.Event) {
        switch (event, target) {
        case (.workingNamesFirst, .workingDirectory(let status, let list)):
            summary?.attributedStringValue = Self.summary(files: Self.changedFileCount(status), stat: nil)
            list.show(workingDirectorySections(status, unstagedStats: [:], stagedStats: [:]), keepingPlace: !holdsSelection)
        case (.workingStats(let stats), .workingDirectory(let status, let list)):
            summary?.attributedStringValue = Self.summary(files: Self.changedFileCount(status), stat: Self.total(Array(stats.unstaged.values) + Array(stats.staged.values)))
            list.show(workingDirectorySections(status, unstagedStats: stats.unstaged, stagedStats: stats.staged), keepingPlace: !holdsSelection)
        case (.commitFilesSlow(let id), .commit(let commit, let section)) where id == commit.id:
            section.header.stringValue = String(localized: "detail.files.loading", defaultValue: "Loading files…", bundle: .module)
            section.list.freshness = .loading
        case (.commitFiles(let loaded, let files), .commit(let commit, let section)) where loaded.id == commit.id:
            switch files {
            case .success(let files): showCommitFiles(files, of: commit, in: section)
            case .failure(let error):
                section.header.stringValue = Self.failureText(error)
                section.list.show([])
            }
            // Only the switch of a merge's base leaves files chosen that the new list has under another source.
            let source = DiffSource.commit(commit, against: model.base(of: commit))
            if selectedFiles.contains(where: { if case .commit = $0.source { $0.source != source } else { false } }) { onFilesReplaced?(section.list.models) }
        default:
            break
        }
    }

    /// The file list and its stats line follow together. A stash lists its files like the working directory it was taken from, staged and unstaged.
    private func showCommitFiles(_ files: DetailViewModel.CommitFiles, of commit: Commit, in section: CommitSection) {
        let base = model.base(of: commit)
        let sections: [FileListView.Section]
        switch files {
        case .stash(let changes):
            sections = Self.stashSections(changes, of: commit)
        case .commit(let changed):
            sections = [FileListView.Section(title: String(localized: "detail.files.title", defaultValue: "Files", bundle: .module, comment: "Section header of a file list"), rows: changed.map { Self.row($0, source: .commit(commit, against: base)) })]
        }
        let all = files.all
        section.header.attributedStringValue = Self.summary(files: all.count, stat: Self.total(all.compactMap(\.stat)))
        if base == .automaticMerge, all.isEmpty { section.header.stringValue = String(localized: "detail.merge.unchanged", defaultValue: "Same as git’s automatic merge", bundle: .module, comment: "In place of the file count of a merge commit compared with git's own merge: they do not differ") }
        section.list.show(sections)
    }

    /// In place of the file count when git could not read the files.
    static func failureText(_ error: any Error) -> String {
        let reason = (error as? GitError)?.details ?? error.localizedDescription
        return String(localized: "detail.files.failed", defaultValue: "The files could not be read: \(reason)", bundle: .module, comment: "In place of a commit's file count; the argument is git's error output")
    }

    /// "3 files · +18 −9", the counts left out until they are known.
    static func summary(files: Int, stat: DiffStat?) -> NSAttributedString {
        let text = NSMutableAttributedString(string: String(localized: "detail.files.count", defaultValue: "\(files) files", bundle: .module), attributes: [.font: Theme.caption, .foregroundColor: Theme.inkMuted])
        guard let stat, stat.added + stat.removed > 0 else { return text }
        text.append(NSAttributedString(string: " · ", attributes: [.font: Theme.caption, .foregroundColor: Theme.inkMuted]))
        text.append(FileRowView.statText(stat))
        return text
    }

    static func total(_ stats: [DiffStat]) -> DiffStat {
        stats.reduce(DiffStat(added: 0, removed: 0)) { DiffStat(added: $0.added + $1.added, removed: $0.removed + $1.removed) }
    }

    /// A file with staged and unstaged changes counts once.
    private static func changedFileCount(_ status: RepositoryStatus) -> Int {
        Set(status.unstaged.map(\.path) + status.staged.map(\.path) + status.conflicted.map(\.path)).count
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
                FileRowView.Model(selection: FileSelection(path: file.path, originalPath: nil, source: .added(commit: untrackedCommit)), letter: String(FileState.added.rawValue), color: FileState.added.tint, stat: file.stat, note: nil, state: nil)
            }
        }
        let staged = changes.staged.map { row($0, source: .revisions(base: base, target: index)) }
        return [
            FileListView.Section(title: String(localized: "detail.files.unstaged", defaultValue: "Unstaged  \(unstaged.count)", bundle: .module, comment: "File list section header with its count"), rows: unstaged, key: "unstaged"),
            FileListView.Section(title: String(localized: "detail.files.staged", defaultValue: "Staged  \(staged.count)", bundle: .module, comment: "File list section header with its count"), rows: staged, key: "staged"),
        ]
    }
}
