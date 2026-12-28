import GitBonsaiCore
import AppKit
import GitEngine

/// The detail panel while several commits are selected: what is compared, the git command behind it and the files that differ.
/// Two commits compare directly, or from their merge base when they sit on different branches; a run on one line is combined like a squash; anything else lists each commit on its own.
/// A commit selected together with the working directory compares with the working tree, the commit always the base: staged and unstaged changes together, untracked files as added, nothing to stage or discard.
@MainActor
final class ComparisonDetail: NSObject {
    private let commits: [Commit]
    /// Set when the commit is compared with the working tree.
    let workingTreeBase: Commit?
    fileprivate let headline: NSTextField
    fileprivate let command: NSTextField
    fileprivate let note: NSTextField
    fileprivate let baseSwitch = Checkbox(String(localized: "detail.comparison.sinceBase", defaultValue: "since common base", bundle: .module, comment: "Checkbox: compare two commits from their merge base"))
    fileprivate var filesHeader: FileListSummary?
    fileprivate var list: FileListView?
    /// The file list was replaced after the base switch changed; an open diff follows its file.
    var onFilesReplaced: (([FileRowView.Model]) -> Void)?
    private var comparison: CommitComparison?
    private var sinceMergeBase = false
    private let model: ComparisonModel
    private var loadTask: Task<Void, Never>?
    private var loadGeneration = 0
    /// The comparison or its files are still being read; tests wait for it before they look at the panel.
    private(set) var isBusy = false

    init(commits: [Commit], workingTreeBase: Commit?, worktree: Worktree, label: (_ font: NSFont, _ color: NSColor) -> NSTextField) {
        self.commits = commits
        self.workingTreeBase = workingTreeBase
        model = ComparisonModel(worktree: worktree)
        headline = label(Theme.title, Theme.ink)
        command = label(Theme.monoSmall, Theme.inkMuted)
        command.isSelectable = true
        // The comparison's block stays fixed above its files, so neither line may grow with the number of commits.
        for field in [headline, command] {
            field.maximumNumberOfLines = Theme.Detail.headlineLines
            field.cell?.truncatesLastVisibleLine = true
        }
        note = label(Theme.caption, Theme.inkMuted)
        super.init()
        headline.stringValue = String(localized: "common.commitCount", defaultValue: "\(commits.count) commits", bundle: .module)
        note.isHidden = true
        baseSwitch.isHidden = true
        baseSwitch.target = self
        baseSwitch.action = #selector(toggleBase(_:))
        baseSwitch.toolTip = String(localized: "detail.comparison.sinceBaseToolTip", defaultValue: "Only the changes of the newer commit since the common ancestor (git diff <a>...<b>)", bundle: .module)
    }

    fileprivate func load() {
        if let base = workingTreeBase {
            describeWorkingTree(against: base)
            startLoad { await $0.loadFiles(replacing: false) { try await $0.files(against: base.id) } }
            return
        }
        let model = model
        let commits = commits
        startLoad { detail in
            let comparison = await model.comparison(of: commits)
            guard !Task.isCancelled else { return }
            detail.comparison = comparison
            detail.describe()
            await detail.loadFiles(replacing: false)
        }
    }

    /// Replaces the running read with `work`.
    private func startLoad(_ work: @escaping @MainActor (ComparisonDetail) async -> Void) {
        loadTask?.cancel()
        loadGeneration += 1
        let generation = loadGeneration
        isBusy = true
        loadTask = Task { [weak self] in
            guard let self else { return }
            await work(self)
            if loadGeneration == generation { isBusy = false }
        }
    }

    func cancel() {
        loadTask?.cancel()
    }

    /// The working tree changed, for instance after an edit or staging: the files are read again.
    func workingTreeChanged() {
        guard let base = workingTreeBase else { return }
        startLoad { await $0.loadFiles(replacing: true) { try await $0.files(against: base.id) } }
    }

    @objc private func toggleBase(_ sender: Checkbox) {
        sinceMergeBase = sender.isOn
        describe()
        startLoad { await $0.loadFiles(replacing: true) }
    }

    // MARK: Text

    private func describe() {
        guard let comparison else { return }
        switch comparison {
        case .pair(let older, let newer, let base):
            headline.stringValue = "\(older.shortID) → \(newer.shortID) · " + String(localized: "common.commitCount", defaultValue: "\(2) commits", bundle: .module)
            command.stringValue = sinceMergeBase ? "git diff \(older.shortID)...\(newer.shortID)" : "git diff \(older.shortID) \(newer.shortID)"
            baseSwitch.isHidden = base == nil
            note.isHidden = base == nil
            if let base {
                let text: LocalizedStringResource = sinceMergeBase ? LocalizedStringResource("detail.comparison.sinceBaseNote", defaultValue: "Only what \(newer.id.pill) changed since the common base \(base.pill).", bundle: .module) : LocalizedStringResource("detail.comparison.differentBranches", defaultValue: "The commits are on different branches; the diff also contains what only \(older.id.pill) has.", bundle: .module)
                note.setText(text)
            }
        case .run(let run):
            let oldest = run[run.count - 1]
            headline.stringValue = "\(oldest.shortID) → \(run[0].shortID) · " + String(localized: "common.commitCount", defaultValue: "\(run.count) commits", bundle: .module)
            command.stringValue = oldest.parents.isEmpty ? "git diff " + String(localized: "detail.comparison.emptyTree", defaultValue: "<empty tree>", bundle: .module, comment: "Stands for git's empty tree in a shown git command") + " \(run[0].shortID)" : "git diff \(oldest.shortID)^ \(run[0].shortID)"
            note.stringValue = String(localized: "detail.comparison.combined", defaultValue: "Combined like a squash.", bundle: .module)
            note.isHidden = false
        case .separate(let commits):
            // The SHAs of every commit would fill lines; the oldest and newest name the span, the files below name each commit.
            headline.stringValue = String(localized: "detail.comparison.separateRange", defaultValue: "\(commits[commits.count - 1].shortID) … \(commits[0].shortID) · \(commits.count) commits", bundle: .module, comment: "Headline of commits compared one by one: the oldest and newest short SHA, then the count")
            headline.toolTip = commits.reversed().map(\.shortID).joined(separator: ", ")
            command.stringValue = "git show " + commits.map(\.shortID).joined(separator: " ")
            command.toolTip = command.stringValue
            note.stringValue = String(localized: "detail.comparison.notCombined", defaultValue: "No combined diff: the commits don’t follow each other directly on one line, so a single diff would also show the changes in between. Each commit stands on its own.", bundle: .module)
            note.isHidden = false
        }
    }

    private func describeWorkingTree(against base: Commit) {
        headline.stringValue = String(localized: "detail.comparison.toWorkingDirectory", defaultValue: "\(base.shortID) → Working Directory", bundle: .module, comment: "Headline of a commit compared with the working directory; the argument is the commit's short SHA.")
        command.stringValue = "git diff \(base.shortID)"
        note.stringValue = String(localized: "detail.comparison.workingDirectoryNote", defaultValue: "Staged and unstaged changes together; untracked files are listed as added.", bundle: .module)
        note.isHidden = false
    }

    // MARK: Files

    /// Reads the files with `read` and shows them, or git's reason when they cannot be read.
    private func loadFiles(replacing: Bool, _ read: (ComparisonModel) async throws -> [ComparisonModel.Files]) async {
        do {
            let files = try await read(model)
            guard !Task.isCancelled else { return }
            show(files)
        } catch {
            guard !Task.isCancelled else { return }
            filesHeader?.stringValue = DetailFilesController.failureText(error)
            list?.show([])
        }
        if replacing, let list { onFilesReplaced?(list.models) }
    }

    private func loadFiles(replacing: Bool) async {
        guard let comparison else { return }
        await loadFiles(replacing: replacing) { [sinceMergeBase] in try await $0.files(in: comparison, sinceMergeBase: sinceMergeBase) }
    }

    /// A commit whose files cannot be read says so in its section's header; the others still list theirs.
    private func show(_ files: [ComparisonModel.Files]) {
        let sections = files.map { group in
            let title: String = switch (group.group, group.changed) {
            case (.files, _): String(localized: "detail.files.title", defaultValue: "Files", bundle: .module, comment: "Section header of a file list")
            case (.untracked, _): String(localized: "detail.comparison.untracked", defaultValue: "Untracked", bundle: .module, comment: "Section header of the untracked files in a comparison with the working directory")
            case (.commit(let commit), .success): commit.shortID
            case (.commit(let commit), .failure(let error)): String(localized: "detail.comparison.commitFailed", defaultValue: "\(commit.shortID) unreadable: \((error as? GitError)?.summary.plain ?? error.localizedDescription)", bundle: .module, comment: "Section header of one of several compared commits whose files git could not read; the arguments are its short SHA and git's reason")
            }
            var section = FileListView.Section(title: title, rows: ((try? group.changed.get()) ?? []).map { Self.row($0, source: group.source) })
            if case .commit(let commit) = group.group {
                section.isName = true
                // A long reason is cut off in the header.
                section.toolTip = if case .success = group.changed { commit.subject } else { title }
            }
            return section
        }
        let all = files.flatMap { (try? $0.changed.get()) ?? [] }
        filesHeader?.attributedStringValue = DetailFilesController.summary(files: all.count, stat: DetailFilesController.total(all.compactMap(\.stat)))
        list?.show(sections)
    }

    private static func row(_ file: ChangedFile, source: DiffSource) -> FileRowView.Model {
        FileRowView.Model(selection: FileSelection(path: file.path, originalPath: file.originalPath, source: source), letter: String(file.state.rawValue), color: file.state.tint, stat: file.stat, note: file.stat == nil && file.state != .deleted ? String(localized: "detail.files.binary", defaultValue: "binary", bundle: .module, comment: "Note on a file row: a binary file without line counts") : nil, state: file.state)
    }

}

extension DetailView {
    /// Several selected commits, or one with the working directory: what they compare and the files that differ.
    func showComparison(of commits: [Commit], workingTreeBase: Commit?, worktree: Worktree) -> ComparisonDetail {
        reset(title: String(localized: "detail.comparison.title", defaultValue: "Comparison", bundle: .module, comment: "Detail panel title while several commits are selected"))
        let panel = ComparisonDetail(commits: commits, workingTreeBase: workingTreeBase, worktree: worktree) { [unowned self] font, color in label("", font: font, color: color, wraps: true) }
        add(panel.headline)
        add(panel.command)
        add(panel.note)
        add(panel.baseSwitch, fill: false)
        add(divider())
        let summary = files.makeSummary()
        panel.filesHeader = summary
        addScrolling(summary)
        panel.list = makeFileList()
        panel.load()
        return panel
    }
}
