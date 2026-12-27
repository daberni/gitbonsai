import Foundation
import GitEngine

/// The history of one file: its uncommitted changes and every commit that changed it up to `HEAD`, followed through renames, with one of them selected.
/// Opened from an older commit it finds what the file is called today first, so newer commits are listed too; a commit outside `HEAD`'s history starts the list itself.
/// One read of the list runs at a time and shows its commits as they arrive; closing or opening another file stops it.
@MainActor
package final class FileHistoryModel {
    /// Where a history is opened: a file as it was called in a commit or is called in the working directory.
    package struct Start: Equatable {
        package let path: String
        /// Nil for the working directory.
        let commit: ObjectName?

        /// Nil for a file git does not track, which has no history.
        package init?(_ selection: FileSelection, status: RepositoryStatus?) {
            path = selection.path
            switch selection.source {
            case .commit(let commit, _): self.commit = commit.id
            case .revisions(_, let target): commit = target
            case .unstaged, .staged: commit = nil
            case .workingTree:
                if status?.entries.contains(where: { $0.isUntracked && $0.path == selection.path }) == true { return nil }
                commit = nil
            case .untracked, .added: return nil
            }
        }
    }

    package enum Entry: Hashable, Identifiable {
        /// Staged and unstaged changes together, against `HEAD`.
        case uncommitted(ChangedFile, head: ObjectName)
        case commit(FileRevision)

        package enum ID: Hashable {
            case uncommitted
            case commit(ObjectName)
        }

        package var id: ID {
            switch self {
            case .uncommitted: .uncommitted
            case .commit(let revision): .commit(revision.id)
            }
        }

        package var file: ChangedFile {
            switch self {
            case .uncommitted(let file, _): file
            case .commit(let revision): revision.file
            }
        }

        /// What the diff shows for the entry.
        package var selection: FileSelection {
            let source: DiffSource = switch self {
            case .uncommitted(_, let head): .workingTree(base: head)
            case .commit(let revision): .commit(revision.commit)
            }
            return FileSelection(path: file.path, originalPath: file.originalPath, source: source)
        }
    }

    package enum Phase {
        case loading
        case loaded
        case failed(any Error)
    }

    package enum Event {
        /// The entries or the phase changed; the selection may point to another row.
        case list
        /// Another entry is selected, or the selected one shows something else than before.
        case selection
    }

    /// How often a list that is still loading shows what arrived.
    private static let publishInterval = Duration.milliseconds(100)

    package var onEvent: ((Event) -> Void)?
    package private(set) var entries: [Entry] = []
    package private(set) var phase = Phase.loading
    package private(set) var selected: Entry? {
        didSet { if selected != oldValue { onEvent?(.selection) } }
    }

    private let state: RepositoryState
    private let worktree: Worktree
    package private(set) var start: Start
    /// The file's name in a commit, from which its name in `HEAD` is found; it moves along with `HEAD`.
    private var anchor: (path: String, commit: ObjectName)?
    /// The list reaches up to `HEAD`; a rewrite of the anchor's commit then keeps the list there.
    private var followsHead = false
    /// The `HEAD` the list was read for.
    private var listedHead: ObjectName?
    private var listed: [FileRevision] = []
    /// Commits that were opened but that git leaves out of the list, as it follows one name at a time where branches ran in parallel.
    private var extras: [FileRevision] = []
    private var listTask: Task<Void, Never>?
    private var lookupTask: Task<Void, Never>?

    package init(state: RepositoryState, start: Start) {
        self.state = state
        worktree = state.worktree
        self.start = start
    }

    package var isBusy: Bool { listTask != nil || lookupTask != nil }

    /// What the file is called now, for the window's title.
    package var path: String { uncommitted?.file.path ?? anchor?.path ?? start.path }

    // MARK: Opening

    /// Starts over at `newStart`, or reads the first time.
    package func open(_ newStart: Start) {
        close()
        start = newStart
        anchor = nil
        followsHead = false
        listed = []
        extras = []
        selected = nil
        read()
    }

    package func retry() {
        read()
    }

    package func close() {
        listTask?.cancel()
        listTask = nil
        lookupTask?.cancel()
        lookupTask = nil
    }

    /// The repository was read again: a moved `HEAD` reads the list again, a new status only changes the entry of the uncommitted changes.
    package func refresh() {
        if state.headSHA != listedHead { return read() }
        guard listTask == nil else { return }
        publish()
        keepSelection(at: 0)
    }

    // MARK: Selecting

    package func select(_ id: Entry.ID) {
        guard let entry = entries.first(where: { $0.id == id }) else { return }
        lookupTask?.cancel()
        lookupTask = nil
        selected = entry
    }

    /// Selects the commit that made the file what it is in `version`: that commit itself or, when it left the file alone, the last one before it that did not.
    package func select(_ version: Blame.Version) {
        if entries.contains(where: { $0.id == .commit(version.commit) }) { return select(.commit(version.commit)) }
        lookupTask?.cancel()
        lookupTask = Task { [weak self, worktree] in
            let result = await Result { try await Self.newest(of: version.path, upTo: version.commit, in: worktree) }
            guard let self, !Task.isCancelled else { return }
            lookupTask = nil
            switch result {
            case .success(let revision?): show(revision)
            case .success(nil): break
            case .failure(let error): fail(error)
            }
        }
    }

    private func show(_ revision: FileRevision) {
        if !listed.contains(where: { $0.id == revision.id }) { extras.append(revision) }
        publish()
        select(.commit(revision.id))
    }

    /// The selected entry may be gone or show something else: it stays when it is still listed, otherwise its neighbour at `index` takes over.
    private func keepSelection(at index: Int) {
        guard let selected else { return }
        self.selected = entries.first { $0.id == selected.id } ?? (entries.isEmpty ? nil : entries[min(index, entries.count - 1)])
    }

    // MARK: Reading

    private func read() {
        listTask?.cancel()
        let head = state.headSHA
        listedHead = head
        phase = .loading
        // The first read shows commits as they arrive; a later one replaces the list once it is complete.
        let isFirst = listed.isEmpty
        if start.commit == nil, anchor == nil, let head { anchor = (headPath(ofWorkingPath: start.path), head) }
        publish()
        if selected == nil, start.commit == nil { selected = entries.first }
        let signpost = Signposts.begin("fileHistory.load", start.path)
        listTask = Task { [weak self] in
            let result = await Result { try await self?.readList(head: head, publishing: isFirst) }
            // A read that was replaced leaves the list to its successor.
            guard !Task.isCancelled else { return signpost.end("cancelled") }
            guard let self else { return signpost.end("cancelled") }
            listTask = nil
            switch result {
            case .success:
                phase = .loaded
                signpost.end("finished")
                onEvent?(.list)
            case .failure(let error):
                signpost.end("failed")
                fail(error)
            }
        }
    }

    private func fail(_ error: any Error) {
        phase = .failed(error)
        onEvent?(.list)
    }

    private func readList(head: ObjectName?, publishing: Bool) async throws {
        // The opened commit shows at once; finding today's name and the whole list can take longer.
        if let commit = start.commit, selected == nil, let revision = try await Self.newest(of: start.path, upTo: commit, in: worktree) {
            try Task.checkCancellation()
            show(revision)
        }
        let from = anchor ?? start.commit.map { (start.path, $0) }
        guard let from else { return }
        let current = try await worktree.currentPath(of: from.path, at: from.commit)
        try Task.checkCancellation()
        followsHead = followsHead || current != nil
        let path = current ?? from.path
        if followsHead, let head { anchor = (path, head) }
        var read: [FileRevision] = []
        var published = ContinuousClock.now
        for try await revision in worktree.fileHistory(of: path, upTo: followsHead ? .head : from.commit.revision) {
            read.append(revision)
            guard publishing, published.duration(to: .now) > Self.publishInterval else { continue }
            listed = read
            publish()
            published = .now
        }
        try Task.checkCancellation()
        let row = selected.flatMap { selected in entries.firstIndex { $0.id == selected.id } } ?? 0
        listed = read
        extras.removeAll { extra in read.contains { $0.id == extra.id } }
        publish()
        if selected == nil { selected = entries.first } else { keepSelection(at: row) }
    }

    /// The last commit up to `commit` that changed the file.
    private nonisolated static func newest(of path: String, upTo commit: ObjectName, in worktree: Worktree) async throws -> FileRevision? {
        for try await revision in worktree.fileHistory(of: path, upTo: commit.revision) { return revision }
        return nil
    }

    private func publish() {
        var revisions = listed
        for extra in extras where !listed.contains(where: { $0.id == extra.id }) {
            revisions.insert(extra, at: revisions.firstIndex { $0.commit.committerDate < extra.commit.committerDate } ?? revisions.endIndex)
        }
        entries = [uncommitted].compactMap { $0 } + revisions.map(Entry.commit)
        onEvent?(.list)
    }

    // MARK: Uncommitted changes

    private var uncommitted: Entry? {
        guard followsHead || start.commit == nil, let head = state.headSHA, let path = anchor?.path else { return nil }
        let changes = (state.status?.entries ?? []).filter { !$0.isUntracked && !$0.isIgnored && $0.headPath == path }
        // After a staged rename another new file can have the old name; the one that was opened counts.
        guard let entry = changes.first(where: { $0.path == start.path }) ?? changes.first else { return nil }
        return .uncommitted(ChangedFile(path: entry.path, originalPath: entry.isRenamed ? entry.originalPath : nil, state: entry.stateAgainstHead), head: head)
    }

    private func headPath(ofWorkingPath path: String) -> String {
        state.status?.entries.first { $0.path == path && !$0.isUntracked }?.headPath ?? path
    }
}

private extension StatusEntry {
    var isRenamed: Bool { indexState == .renamed || worktreeState == .renamed }

    /// The file's name in `HEAD`. A copy is a file of its own.
    var headPath: String { isRenamed ? originalPath ?? path : path }

    /// Staged and unstaged changes as one.
    var stateAgainstHead: FileState {
        if conflict != nil { return .unmerged }
        if worktreeState == .deleted || indexState == .deleted { return .deleted }
        if isRenamed { return .renamed }
        return indexState == .added || indexState == .copied ? .added : .modified
    }
}
