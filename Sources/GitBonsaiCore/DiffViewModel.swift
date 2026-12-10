import Foundation
import System
import GitEngine

/// What a diff view reads for one file: the diff, the whole file or the word diff by the mode and options, the raw sides of an image, and the syntax colours. One read runs at a time; a newer one replaces it.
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
        package var words: FileDiff?
        package var encoding: WideTextEncoding?
        package var images: ImageSides?
        /// The file changed, but only in what the whitespace options leave out; `diff` then has the file without hunks.
        package var onlyLeftOut = false
    }

    /// Sides up to this size load with the diff; larger ones wait until asked for.
    nonisolated static let automaticImageLimit = 32 << 20

    package enum Event {
        /// A read finished with the diff or the original error. The model has traced it.
        case read(FileSelection, Result<Read, Error>)
        case syntax(FileSelection, DiffSyntax)
    }

    package var onEvent: ((Event) -> Void)?

    /// The worktree the panel shows; another worktree gets new models.
    let worktree: Worktree
    private let trace: TraceSink
    /// The trace of the running read; a read stopped before it reports ends as cancelled.
    private var runningTrace: DiffLoadTrace?
    private var readTask: Task<Void, Never>?
    private var highlightTask: Task<Void, Never>?

    package init(worktree: Worktree, trace: TraceSink) {
        self.worktree = worktree
        self.trace = trace
    }

    /// A model of its own on the same worktree, for another diff shown at the same time.
    package func sibling() -> DiffViewModel {
        DiffViewModel(worktree: worktree, trace: trace)
    }

    /// Reads the diff, and in the "Whole file" mode also the whole file; all are read before `.read` reports. A binary file is checked for UTF-16 text.
    /// A changed image also reads both of its sides. Under the options the word diff is read beside the diff, whose hunks the actions apply; in the "Whole file" mode the whole file is the word diff.
    /// A read still running stops and reports nothing, and so does the highlight of the file before.
    package func load(_ selection: FileSelection, mode: DiffMode, options: DiffOptions, loadingLargeImages: Bool) {
        cancel()
        let worktree = worktree
        let started = DiffLoadTrace(selection: selection, repository: worktree.path)
        started.record(.started, to: trace)
        runningTrace = started
        readTask = Task { [weak self] in
            let start = ContinuousClock.now
            let result: Result<Read, Error>
            do { result = .success(try await Self.read(selection, mode: mode, options: options, loadingLargeImages: loadingLargeImages, from: worktree)) } catch { result = .failure(error) }
            guard let self, !Task.isCancelled else { return }
            let duration = start.duration(to: .now)
            runningTrace = nil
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
            onEvent?(.read(selection, result))
        }
    }

    /// Parses both versions of the shown hunks off the main thread; reports nothing for a language without a grammar or when neither side can be read.
    package func highlight(_ diff: FileDiff, of selection: FileSelection) {
        cancelHighlight()
        let worktree = worktree
        highlightTask = Task { [weak self] in
            let syntax = await Task.detached(priority: .userInitiated) { await DiffSyntax.load(diff, path: selection.path, source: selection.source, from: worktree) }.value
            guard let self, !Task.isCancelled, let syntax else { return }
            onEvent?(.syntax(selection, syntax))
        }
    }

    /// The hunks are no longer shown: their colours are not needed.
    package func cancelHighlight() {
        highlightTask?.cancel()
        highlightTask = nil
    }

    /// The view closed or moved on: running reads stop and report nothing.
    package func cancel() {
        readTask?.cancel()
        readTask = nil
        runningTrace?.record(.cancelled, to: trace)
        runningTrace = nil
        highlightTask?.cancel()
        highlightTask = nil
    }

    private nonisolated static func read(_ selection: FileSelection, mode: DiffMode, options: DiffOptions, loadingLargeImages: Bool, from worktree: Worktree) async throws -> Read {
        let whitespace = options.whitespace
        async let diff = worktree.diff(of: selection.path, originalPath: selection.originalPath, in: selection.source, whitespace: whitespace)
        async let full = mode == .file ? worktree.diff(of: selection.path, originalPath: selection.originalPath, in: selection.source, fullFile: true, whitespace: whitespace, words: options.wordDiff) : nil
        async let words = mode == .diff && options.wordDiff ? worktree.diff(of: selection.path, originalPath: selection.originalPath, in: selection.source, whitespace: whitespace, words: true) : nil
        let (readDiff, readFull, readWords) = try await (diff, full, words)
        guard let readDiff else {
            // git prints nothing for a file whose every change is left out; the plain diff tells it from a file without changes.
            guard whitespace.isFiltering, let plain = try await worktree.diff(of: selection.path, originalPath: selection.originalPath, in: selection.source) else { return Read() }
            let withoutHunks = FileDiff(path: plain.path, oldPath: plain.oldPath, isCopy: plain.isCopy, similarity: plain.similarity, isNew: plain.isNew, isDeleted: plain.isDeleted, isBinary: plain.isBinary, oldMode: plain.oldMode, newMode: plain.newMode, hunks: [], rawHeader: Data())
            return Read(diff: withoutHunks, onlyLeftOut: true)
        }
        var read = Read(diff: readDiff, full: readFull, words: readWords)
        read.images = await imageSides(of: readDiff, selection: selection, from: worktree, loadingLarge: loadingLargeImages)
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
