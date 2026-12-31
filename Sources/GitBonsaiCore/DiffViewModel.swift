import Foundation
import System
import GitEngine

/// What the diff pane reads for the files it shows, one file or several stacked: the diffs with one git call per source, and per file the whole file by its mode, the raw sides of an image, and the syntax colours.
/// It holds the options all files share, which the app sets for every diff at once, and the settings of every selected file: a file that enters the selection starts with the last choice and keeps its own until it leaves. It also holds the rules every diff view follows: a new selection shows each file even without changes, a reload drops files whose changes are gone and keeps what a file shows when its read fails.
/// One read runs at a time; a newer one replaces it and keeps what the older one promised.
@MainActor
package final class DiffViewModel {
    /// The raw bytes of one side of a changed image, or why there are none. The app decodes them.
    package enum ImageSide: Sendable {
        /// The file does not exist on this side: added or deleted.
        case absent
        /// Larger than what loads on its own.
        case tooLarge(byteCount: Int)
        case data(Data)
        case unreadable(byteCount: Int?)
    }

    /// Both sides of a changed image, or that a side is a Git LFS pointer.
    package enum ImageSides: Sendable {
        case sides(old: ImageSide, new: ImageSide)
        case lfsPointer
    }

    package struct Read: Sendable {
        package var diff: FileDiff?
        package var full: FileDiff?
        package var encoding: WideTextEncoding?
        package var images: ImageSides?
        /// The file changed, but only in whitespace, which its options leave out; `diff` then has the file without hunks.
        package var onlyLeftOut = false
    }

    /// Where a view goes after a read.
    package enum Scroll: Comparable, Sendable {
        /// The same files read again stay where they are.
        case keep
        /// To the top, or in the "Whole file" mode to the first change; `sideways` also back to the left edge, for other files.
        case start(sideways: Bool)

        /// The stronger reset wins when reads replace each other.
        private var strength: Int {
            switch self {
            case .keep: 0
            case .start(let sideways): sideways ? 2 : 1
            }
        }

        package static func < (lhs: Scroll, rhs: Scroll) -> Bool { lhs.strength < rhs.strength }
    }

    /// One read of all files shown or some of them.
    package struct Update {
        /// What each file shows now. A file whose reload failed keeps what it shows and has no entry.
        package var results: [FileSelection: Result<Read, Error>] = [:]
        /// Files whose changes are gone since the last read; they no longer belong to `files`.
        package var gone: [FileSelection] = []
        /// Untracked files that are in the index now and still have unstaged changes, such as after staging some of their lines, with the unstaged file that replaces each in `files` and `results`.
        package var moved: [FileSelection: FileSelection] = [:]
        /// Where the view of each file in `results` goes.
        package var scrolls: [FileSelection: Scroll] = [:]
    }

    package enum Event {
        /// A read finished; the model has traced it.
        case read(Update)
        case syntax(FileSelection, DiffSyntax)
        case blame(FileSelection, Result<Blame, any Error>)
    }

    /// Sides up to this size load with the diff; larger ones wait until asked for.
    private nonisolated static let automaticImageLimit = 32 << 20

    /// Files read or highlighted at the same time. Every running git holds threads and file descriptors of the app, so a diff of many files must not start one for each.
    private nonisolated static let maximumParallelFiles = 8

    package var onEvent: ((Event) -> Void)?

    /// The worktree the panel shows; another worktree gets a new model.
    let worktree: Worktree
    package private(set) var files: [FileSelection] = []
    /// How each selected file is shown, also while the selection is too large to show.
    private var settings: [FileSelection: DiffSettings] = [:]
    /// How the lines of every file are read and drawn.
    package private(set) var options: DiffOptions
    package var isReading: Bool { readTask != nil }

    private let preferences: DiffPreferences
    private let trace: TraceSink
    /// Images over the automatic limit load for these files once asked for.
    private var largeImages: Set<FileSelection> = []
    /// What a read promises for a file: its scroll, and whether it leaves without changes, which only a reload does.
    private typealias Promise = (scroll: Scroll, dropsGone: Bool)
    /// The files of the running read.
    private var promises: [FileSelection: Promise] = [:]
    /// The traces of the running read; a read stopped before it reports ends as cancelled.
    private var runningTraces: [DiffLoadTrace] = []
    private var readTask: Task<Void, Never>?
    private var highlightTasks: [FileSelection: Task<Void, Never>] = [:]
    /// Files whose colours wait for a running one to finish, the one asked for last at the end.
    private var waitingHighlights: [(file: FileSelection, diff: FileDiff, context: [DiffLine])] = []
    private var blameTask: Task<Void, Never>?
    /// A read, a file's syntax colours or its blame are still under way; tests wait for it before they look at the diff.
    package var isBusy: Bool { readTask != nil || !highlightTasks.isEmpty || !waitingHighlights.isEmpty || blameTask != nil }

    package init(worktree: Worktree, trace: TraceSink, preferences: DiffPreferences) {
        self.worktree = worktree
        self.trace = trace
        self.preferences = preferences
        options = preferences.options
    }

    // MARK: Settings

    package func settings(of file: FileSelection) -> DiffSettings { settings[file] ?? preferences.settings }

    /// These files are selected: the ones selected before keep their settings, new ones start with the last choice. Nothing shows until `show`.
    package func select(_ newFiles: [FileSelection]) {
        cancel()
        files = []
        largeImages = []
        let last = preferences.settings
        settings = Dictionary(newFiles.map { ($0, settings[$0] ?? last) }) { first, _ in first }
    }

    /// The selected files show against another base: each takes its settings along to the selection that replaces it.
    package func keepSettings(in moved: [FileSelection: FileSelection]) {
        for (old, new) in moved { settings[new] = settings.removeValue(forKey: old) }
    }

    /// The file starts in `mode` instead of the last one chosen, before it shows.
    package func start(_ file: FileSelection, in mode: DiffMode) {
        settings[file, default: preferences.settings].mode = mode
    }

    /// Reads the file in the new mode. Files chosen next follow it, unless the mode only comes along with something else, as with blame.
    package func setMode(_ newMode: DiffMode, of file: FileSelection, isChoice: Bool = true) {
        guard let old = settings[file]?.mode, newMode != old else { return }
        settings[file]?.mode = newMode
        if isChoice { preferences.mode = newMode }
        read([file], scroll: .start(sideways: false), dropsGone: false)
    }

    /// Ignoring whitespace reads the files again; invisibles only change how their lines are drawn.
    package func setOptions(_ newOptions: DiffOptions) {
        let old = options
        guard newOptions != old else { return }
        options = newOptions
        if newOptions.ignoresWhitespace != old.ignoresWhitespace { read(files, scroll: .keep, dropsGone: false) }
    }

    /// Both sides of the image are already read.
    package func setImageMode(_ newMode: ImageDiffMode, of file: FileSelection) {
        guard settings[file] != nil else { return }
        settings[file]?.imageMode = newMode
        preferences.imageMode = newMode
    }

    // MARK: Reading

    /// Shows these files. Other files start at the top left and show even without changes; the same files again are read in place.
    package func show(_ newFiles: [FileSelection]) {
        if newFiles == files { return read(files, scroll: .keep, dropsGone: false) }
        select(newFiles)
        files = newFiles
        read(files, scroll: .start(sideways: true), dropsGone: false)
    }

    /// After the index or the working tree changed: files without changes left leave, a read that fails keeps what a file shows.
    package func reload() {
        read(files, scroll: .keep, dropsGone: true)
    }

    package func loadLargeImages(of file: FileSelection) {
        largeImages.insert(file)
        read([file], scroll: .keep, dropsGone: false)
    }

    /// Reads the files again and keeps them all: after a failed read, or while one is edited.
    package func retry() {
        read(files, scroll: .keep, dropsGone: false)
    }

    /// No file is selected any more: running reads stop and report nothing, and a later reload has nothing to read.
    package func close() {
        select([])
    }

    /// Reads these files, together with those of a running read it replaces.
    private func read(_ newFiles: [FileSelection], scroll: Scroll, dropsGone: Bool) {
        for file in newFiles where files.contains(file) {
            let promised = promises[file]
            promises[file] = (max(promised?.scroll ?? scroll, scroll), (promised?.dropsGone ?? true) && dropsGone)
        }
        guard !promises.isEmpty else { return }
        cancelRead()
        let reading = files.filter { promises[$0] != nil }
        let (settings, options, largeImages, worktree) = (settings, options, largeImages, worktree)
        let traces = reading.map { DiffLoadTrace(selection: $0, repository: worktree.path) }
        traces.forEach { $0.record(.started, to: trace) }
        runningTraces = traces
        readTask = Task { [weak self] in
            let start = ContinuousClock.now
            let jobs = reading.map { Job(file: $0, settings: settings[$0] ?? DiffSettings(), options: options, loadsLargeImages: largeImages.contains($0)) }
            var results = await Self.read(jobs, from: worktree)
            let moved = await Self.followAddedFiles(jobs, results: &results, from: worktree)
            guard let self, !Task.isCancelled else { return }
            finish(reading, results: results, moved: moved, traces: traces, duration: start.duration(to: .now))
        }
    }

    private func finish(_ read: [FileSelection], results: [FileSelection: Result<Read, Error>], moved: [FileSelection: FileSelection], traces: [DiffLoadTrace], duration: Duration) {
        let promises = promises
        self.promises = [:]
        readTask = nil
        runningTraces = []
        var update = Update(moved: moved)
        for (shown, trace) in zip(read, traces) {
            let file = moved[shown] ?? shown
            guard let result = results[file], let promise = promises[shown] else { continue }
            Self.record(result, of: trace, duration: duration, to: self.trace)
            switch result {
            case .success(let fileRead) where fileRead.diff == nil && promise.dropsGone: update.gone.append(file)
            // A reload that fails, such as on a lock held for a moment, says nothing about the file.
            case .failure where promise.dropsGone: continue
            default:
                update.results[file] = result
                update.scrolls[file] = promise.scroll
            }
        }
        keepSettings(in: moved)
        update.gone.forEach { settings[$0] = nil }
        files = files.compactMap { update.gone.contains($0) ? nil : moved[$0] ?? $0 }
        onEvent?(.read(update))
    }

    private static func record(_ result: Result<Read, Error>, of started: DiffLoadTrace, duration: Duration, to trace: TraceSink) {
        switch result {
        case .success(let read): started.record(.finished(read.diff == nil ? "no changes" : "\(read.diff?.hunks.count ?? 0) hunks", duration), to: trace)
        case .failure(let error):
            let diagnostic = if let gitError = error as? GitError, !gitError.stderr.isEmpty {
                gitError.visibleText
            } else {
                String(describing: error)
            }
            started.record(.failed(diagnostic, duration), to: trace)
        }
    }

    /// The whole file of `selection`, read as the "Whole file" mode reads it, once the "Diff" mode first shows unchanged lines between its hunks.
    package func wholeFile(of selection: FileSelection) async throws -> FileDiff? {
        try await Self.wholeFile(of: selection, options: options, from: worktree)
    }

    private nonisolated static func wholeFile(of selection: FileSelection, options: DiffOptions, from worktree: Worktree) async throws -> FileDiff? {
        try await worktree.diff(of: selection.path, originalPath: selection.originalPath, in: selection.source, fullFile: true, ignoringWhitespace: options.ignoresWhitespace)
    }

    // MARK: Highlighting

    /// Parses both versions of a file's shown hunks and the unchanged `context` lines shown with them off the main thread; reports nothing for a language without a grammar or when neither side can be read.
    package func highlight(_ diff: FileDiff, context: [DiffLine], of selection: FileSelection) {
        cancelHighlight(of: selection)
        waitingHighlights.append((selection, diff, context))
        startWaitingHighlights()
    }

    /// The file asked for last goes first: it is the one most likely still in view.
    private func startWaitingHighlights() {
        while highlightTasks.count < Self.maximumParallelFiles, let (file, diff, context) = waitingHighlights.popLast() {
            let worktree = worktree
            highlightTasks[file] = Task { [weak self] in
                let syntax = await Task.detached(priority: .userInitiated) { await DiffSyntax.load(diff, context: context, path: file.path, source: file.source, from: worktree) }.value
                guard let self, !Task.isCancelled else { return }
                highlightTasks[file] = nil
                startWaitingHighlights()
                if let syntax { onEvent?(.syntax(file, syntax)) }
            }
        }
    }

    /// The file's hunks are no longer shown: their colours are not needed.
    package func cancelHighlight(of selection: FileSelection) {
        highlightTasks.removeValue(forKey: selection)?.cancel()
        waitingHighlights.removeAll { $0.file == selection }
        startWaitingHighlights()
    }

    // MARK: Blame

    /// Reads who last changed each line of the file's new version. A newer read replaces a running one.
    package func blame(_ file: FileSelection) {
        cancelBlame()
        guard let target = file.blameTarget else { return }
        let worktree = worktree
        blameTask = Task { [weak self] in
            let result = await Signposts.measure("blame.load", file.path) { await Result { try await worktree.blame(file.path, at: target) } }
            guard let self, !Task.isCancelled else { return }
            blameTask = nil
            onEvent?(.blame(file, result))
        }
    }

    package func cancelBlame() {
        blameTask?.cancel()
        blameTask = nil
    }

    private func cancelRead() {
        readTask?.cancel()
        readTask = nil
        runningTraces.forEach { $0.record(.cancelled, to: trace) }
        runningTraces = []
    }

    private func cancel() {
        cancelRead()
        promises = [:]
        highlightTasks.values.forEach { $0.cancel() }
        highlightTasks = [:]
        waitingHighlights = []
        cancelBlame()
    }

    // MARK: Git

    /// What to read for one file.
    private struct Job: Sendable {
        var file: FileSelection
        let settings: DiffSettings
        let options: DiffOptions
        let loadsLargeImages: Bool
    }

    /// The files whose diffs one git call reads.
    private struct Call: Hashable {
        let source: DiffSource
        let ignoresWhitespace: Bool
    }

    /// Every file's read: the diffs with one git call per source and whitespace option, then for each file what its settings add. When a call fails, its files fail with that error.
    private nonisolated static func read(_ jobs: [Job], from worktree: Worktree) async -> [FileSelection: Result<Read, Error>] {
        var diffs: [FileSelection: Result<FileDiff?, Error>] = [:]
        for (call, group) in Dictionary(grouping: jobs, by: { Call(source: $0.file.source, ignoresWhitespace: $0.options.ignoresWhitespace) }) {
            do {
                let found = try await worktree.diffs(of: group.map { ($0.file.path, $0.file.originalPath) }, in: call.source, ignoringWhitespace: call.ignoresWhitespace)
                for job in group { diffs[job.file] = .success(found[job.file.path]) }
            } catch {
                for job in group { diffs[job.file] = .failure(error) }
            }
        }
        return await withTaskGroup(of: (FileSelection, Result<Read, Error>).self) { group in
            var results: [FileSelection: Result<Read, Error>] = [:]
            for (index, job) in jobs.enumerated() {
                if index >= maximumParallelFiles, let (file, result) = await group.next() { results[file] = result }
                guard let diff = diffs[job.file] else { continue }
                // `Result` instead of a `do`/`catch` that returns from both branches: Swift 6.4.4 loses the group's answers with that in optimized builds.
                group.addTask { (job.file, await Result { try await complete(job, diff: diff.get(), from: worktree) }) }
            }
            for await (file, result) in group { results[file] = result }
            return results
        }
    }

    /// An untracked file without a diff may only have entered the index; when it still has unstaged changes, those take its place.
    private nonisolated static func followAddedFiles(_ jobs: [Job], results: inout [FileSelection: Result<Read, Error>], from worktree: Worktree) async -> [FileSelection: FileSelection] {
        let added = jobs.filter { job in
            guard job.file.source == .untracked, case .success(let read)? = results[job.file] else { return false }
            return read.diff == nil
        }
        guard !added.isEmpty else { return [:] }
        let successors = added.map { job in
            var successor = job
            successor.file = FileSelection(path: job.file.path, originalPath: nil, source: .unstaged)
            return successor
        }
        let found = await read(successors, from: worktree)
        var moved: [FileSelection: FileSelection] = [:]
        for (file, successor) in zip(added.map(\.file), successors.map(\.file)) {
            guard case .success(let read)? = found[successor], read.diff != nil else { continue }
            moved[file] = successor
            results[file] = nil
            results[successor] = .success(read)
        }
        return moved
    }

    /// What the mode and options add to a file's diff. When ignoring whitespace leaves a file without a diff, the plain diff tells hidden changes from no changes.
    private nonisolated static func complete(_ job: Job, diff readDiff: FileDiff?, from worktree: Worktree) async throws -> Read {
        let (selection, mode, options) = (job.file, job.settings.mode, job.options)
        let full = mode == .file ? try await wholeFile(of: selection, options: options, from: worktree) : nil
        guard let readDiff else {
            // git prints nothing for a file whose every change is left out; the plain diff tells it from a file without changes.
            guard options.ignoresWhitespace, let plain = try await worktree.diff(of: selection.path, originalPath: selection.originalPath, in: selection.source) else { return Read() }
            let withoutHunks = FileDiff(path: plain.path, oldPath: plain.oldPath, isCopy: plain.isCopy, similarity: plain.similarity, isNew: plain.isNew, isDeleted: plain.isDeleted, isBinary: plain.isBinary, oldMode: plain.oldMode, newMode: plain.newMode, hunks: [], rawHeader: Data())
            return Read(diff: withoutHunks, onlyLeftOut: true)
        }
        var read = Read(diff: readDiff, full: full)
        read.images = await imageSides(of: readDiff, selection: selection, from: worktree, loadingLarge: job.loadsLargeImages)
        if case .sides = read.images { return read }
        if readDiff.isBinary { read.encoding = await worktree.wideTextEncoding(of: readDiff, in: selection.source) }
        return read
    }

    /// Nothing is read for a file that is no image.
    private nonisolated static func imageSides(of diff: FileDiff, selection: FileSelection, from worktree: Worktree, loadingLarge: Bool) async -> ImageSides? {
        guard ImageFile.isImage(selection.path) else { return nil }
        let sides = worktree.blobSides(of: diff, in: selection.source)
        async let old = imageSide(sides.old, from: worktree, loadingLarge: loadingLarge)
        async let new = imageSide(sides.new, from: worktree, loadingLarge: loadingLarge)
        let (oldSide, newSide) = await (old, new)
        if oldSide.isLFSPointer || newSide.isLFSPointer { return .lfsPointer }
        return .sides(old: oldSide.side, new: newSide.side)
    }

    private nonisolated static func imageSide(_ location: BlobLocation?, from worktree: Worktree, loadingLarge: Bool) async -> (side: ImageSide, isLFSPointer: Bool) {
        guard let location else { return (.absent, false) }
        let byteCount = await worktree.blobSize(at: location)
        if let byteCount, byteCount > automaticImageLimit, !loadingLarge { return (.tooLarge(byteCount: byteCount), false) }
        guard let data = try? await worktree.blobData(at: location) else { return (.unreadable(byteCount: byteCount), false) }
        if LFSPointer(data) != nil { return (.unreadable(byteCount: data.count), true) }
        return (.data(data), false)
    }
}
