import GitBonsaiCore
import AppKit
import GitEngine

/// One file of a diff: what was read for it, how it is shown, and the unchanged lines shown around its hunks. `DiffText` lays it out.
@MainActor
final class DiffFile {
    /// What stands below the file's header.
    enum Content {
        case hunks
        case wholeFile
        case images(old: ImageSideState, new: ImageSideState, mode: ImageDiffMode)
        /// Why there are no lines to show.
        case message(EmptyStateView.Content)
    }

    private(set) var selection: FileSelection
    private(set) var content = Content.message(DiffFile.message(for: nil, encoding: nil))
    private(set) var diff: FileDiff?
    /// The settings the file was read with.
    private(set) var mode = DiffMode.diff
    private(set) var imageMode = ImageDiffMode.sideBySide
    private(set) var style = DiffLineStyle(options: DiffOptions())
    /// Every line of the file: the "Whole file" mode shows them, the diff modes the unchanged ones around its hunks on request.
    private(set) var fileLines: [DiffLine] = []
    /// The unchanged lines a diff shows around its hunks.
    private(set) var gaps = DiffGaps(hunks: [])
    /// The read of the whole file the first expanded gap waits for.
    var wholeFileRead: Task<Void, Never>?
    /// The lines shown have no colours yet; asked for once they come into view.
    var needsColours = false
    /// Both sides of a changed image, or nil for any other file.
    private var images: ImageDiffContent?
    /// Takes the place of the lines when the read has none.
    private var message: EmptyStateView.Content?
    let blame: DiffBlame

    init(_ selection: FileSelection, blame: DiffBlame) {
        self.selection = selection
        self.blame = blame
        // Whatever was blamed before belongs to another file.
        blame.clear()
    }

    // MARK: Taking what was read

    func take(_ result: Result<DiffViewModel.Read, Error>, of selection: FileSelection, settings: DiffSettings, options: DiffOptions) {
        let isSameFile = self.selection == selection
        self.selection = selection
        mode = settings.mode
        style.options = options
        imageMode = settings.imageMode
        var lines: [DiffLine] = []
        switch result {
        case .success(let read):
            diff = read.diff
            images = read.images.flatMap { sides in read.diff.flatMap { ImageDiffLoader.content(of: sides, diff: $0) } }
            lines = read.full?.hunks.flatMap(\.lines) ?? []
            message = read.onlyLeftOut ? Self.leftOutMessage : read.diff?.hunks.isEmpty == false && read.diff?.isBinary == false ? nil : Self.message(for: read.diff, encoding: read.encoding)
        case .failure(let error):
            diff = nil
            images = nil
            message = Self.failure(Self.text(of: error))
        }
        // Lines read anew may stand elsewhere than those blamed before.
        if !isSameFile || lines != fileLines || blame.failure != nil { blame.clear() }
        fileLines = lines
        // The lines shown around the hunks stay while the same file is read again with the same hunks.
        let fresh = DiffGaps(hunks: diff?.hunks ?? [])
        if !isSameFile {
            wholeFileRead?.cancel()
            wholeFileRead = nil
        }
        gaps = isSameFile ? fresh.keepingExpansion(of: gaps) : fresh
        if gaps.needsFileLines, !fileLines.isEmpty { gaps.attach(fileLines: fileLines) }
        style.prepare(diff: diff, fileLines: fileLines)
        chooseContent()
    }

    /// Takes the colours, and with the length of the file how many lines follow the last hunk; returns whether none do, so the row over them leaves.
    func take(_ syntax: DiffSyntax) -> Bool {
        style.syntax = syntax
        // A read of the whole file under way brings the number itself, and drops its lines when the gaps change meanwhile.
        guard wholeFileRead == nil, let lineCount = syntax.lineCount else { return false }
        let before = gaps.hidden.last
        gaps.take(lineCount: lineCount)
        return gaps.hidden.last == 0 && before != 0
    }

    /// The options changed only how lines are drawn.
    func draw(with options: DiffOptions) { style.options = options }

    func compareImages(in newMode: ImageDiffMode) {
        imageMode = newMode
        chooseContent()
    }

    /// Takes who last changed each line; returns whether the file shows other lines now. git's diff of a file that was only renamed has none, the blame has them all.
    func takeBlame(_ result: Result<Blame, any Error>) -> Bool {
        blame.take(result)
        if case .wholeFile = content { return false }
        if let failure = blame.failure {
            message = Self.failure(failure, title: String(localized: "diff.failed.blameTitle", defaultValue: "The blame could not be read", bundle: .module))
        } else if let lines = blame.shown?.lines, !lines.isEmpty {
            fileLines = lines.enumerated().map { DiffLine(kind: .context, text: $1.text, oldNumber: $0 + 1, newNumber: $0 + 1, carriageReturn: $1.carriageReturn) }
            message = nil
        }
        chooseContent()
        return true
    }

    private func chooseContent() {
        content = if case .images(let old, let new, _) = images, let mode = offeredImageModes.shown, mode != .text {
            .images(old: old, new: new, mode: mode)
        } else if let message {
            .message(message)
        } else if mode == .file, !fileLines.isEmpty {
            .wholeFile
        } else {
            .hunks
        }
        needsColours = lineCount > 0
    }

    private var lineCount: Int {
        switch content {
        case .hunks: diff?.hunks.count ?? 0
        case .wholeFile: fileLines.count
        case .images, .message: 0
        }
    }

    // MARK: Images

    /// The image modes the header offers and the one that shows; nil for a file that is no image. Swipe and onion skin need both sides; an added or deleted image only shows alone.
    var offeredImageModes: (shown: ImageDiffMode?, offered: [ImageDiffMode]) {
        guard case .images(let old, let new, let offersText) = images else { return (nil, []) }
        let hasBothSides = if case .image = old, case .image = new { true } else { false }
        let offered = hasBothSides ? ImageDiffMode.offered(includingText: offersText) : offersText ? [.sideBySide, .text] : []
        return (offered.contains(imageMode) ? imageMode : .sideBySide, offered)
    }

    // MARK: Lines

    /// Above the lines, about the file as a whole.
    var notices: [String] {
        var notices: [String] = []
        if case .lfsPointer = images { notices.append(String(localized: "diff.image.lfsPointer", defaultValue: "Git LFS pointer: the image itself is stored on the LFS server", bundle: .module, comment: "Notice above the text diff of an image tracked with Git LFS")) }
        if let notice = style.notice { notices.append(notice) }
        if let failure = blame.failure { notices.append(String(localized: "diff.notice.blameFailed", defaultValue: "Blame could not be read: \(failure)", bundle: .module, comment: "Above the whole file; the argument is git's message")) }
        if case .commit(_, .automaticMerge) = selection.source { notices.append(String(localized: "diff.notice.automaticMerge", defaultValue: "Removed lines, markers included, are git’s merge.", bundle: .module, comment: "Above the diff of a merge commit against git's automatic merge; one short line, as the pane can be narrow. Markers are git's conflict markers")) }
        return notices
    }

    /// Blame shows a text that exists in the version shown.
    var showsBlame: Bool {
        guard blame.isOn, mode == .file, images == nil || imageMode == .text, let diff else { return false }
        return !diff.isBinary && !diff.isDeleted
    }

    /// Whether its versions can stand side by side: an added or deleted file has only one.
    var comparesSides: Bool {
        guard case .hunks = content, mode == .sideBySide, let diff else { return false }
        return !diff.isNew && !diff.isDeleted
    }

    /// The lines of the "Whole file" mode; blame leaves the removed ones out.
    var wholeFileLines: [DiffLine] { showsBlame ? fileLines.filter { $0.kind != .removed } : fileLines }

    /// The line of the whole file each hunk starts with.
    var hunkStarts: [(hunk: Int, line: Int)] {
        guard !showsBlame, let diff else { return [] }
        // A hunk starts with the same line in both modes, and a line's pair of old and new number occurs once in the file.
        let lineOfNumbers = Dictionary(fileLines.enumerated().map { (NumberPair($1), $0) }, uniquingKeysWith: { first, _ in first })
        return diff.hunks.enumerated().compactMap { index, hunk in
            hunk.lines.first.flatMap { lineOfNumbers[NumberPair($0)] }.map { (index, $0) }
        }
    }

    /// The lines of a hunk, with the unchanged lines shown around it.
    func shownLines(ofHunk hunk: Int) -> [DiffLine] {
        guard let diff, diff.hunks.indices.contains(hunk) else { return [] }
        return gaps.lines(ofHunk: hunk, diff.hunks[hunk].lines)
    }

    /// The added and removed lines among the shown `lines` of a hunk, as indices into the hunk; context lines, and the unchanged lines shown around the hunk, take no part in a line action.
    func changedLines(_ lines: IndexSet, inHunk hunk: Int) -> IndexSet {
        guard let diff, diff.hunks.indices.contains(hunk) else { return [] }
        let hunkLines = diff.hunks[hunk].lines
        return gaps.hunkLines(lines, ofHunk: hunk).filteredIndexSet { hunkLines[$0].kind != .context }
    }

    /// The unchanged lines whose colours are needed beside those of the hunks.
    var contextLines: [DiffLine] {
        if case .wholeFile = content { return wholeFileLines }
        return gaps.shownLines
    }

    /// Shows more of a gap whose lines are known.
    func expandGap(_ gap: Int, _ direction: DiffGaps.Direction) {
        gaps.expand(gap, direction)
        needsColours = true
    }

    /// Takes the whole file for the gaps. Without lines that fit the hunks the gaps cannot open; their rows leave instead of reading again on every click.
    func attach(wholeFile full: FileDiff?) {
        guard let full, gaps.attach(fileLines: full.hunks.flatMap(\.lines)) else { return gaps.close() }
    }

    // MARK: Messages

    static func text(of error: any Error) -> String {
        guard let gitError = error as? GitError else { return error.localizedDescription }
        return gitError.details ?? gitError.localizedDescription
    }

    static func failure(_ message: String, title: String = String(localized: "diff.failed.title", defaultValue: "The diff could not be read", bundle: .module)) -> EmptyStateView.Content {
        let retry = EmptyStateView.Content.Action(title: String(localized: "diff.failed.retry", defaultValue: "Retry", bundle: .module, comment: "Button below a diff that could not be read"), identifier: "diff.retry")
        return EmptyStateView.Content(title: title, detail: [message], detailIsCode: true, toolTip: message, action: retry)
    }

    /// The file changed only in whitespace, which its options leave out.
    private static var leftOutMessage: EmptyStateView.Content {
        EmptyStateView.Content(title: String(localized: "diff.empty.onlyWhitespace", defaultValue: "Only whitespace changed", bundle: .module), detail: [String(localized: "diff.empty.leftOutHint", defaultValue: "Ignore whitespace hides these changes.", bundle: .module, comment: "Below 'Only whitespace changed'; names the toggle in the diff's header")])
    }

    /// What to say about a diff without lines. A rename or mode change without content change says so rather than "no changes".
    private static func message(for diff: FileDiff?, encoding: WideTextEncoding?) -> EmptyStateView.Content {
        guard let diff else { return EmptyStateView.Content(title: String(localized: "diff.empty.noChanges", defaultValue: "No changes", bundle: .module)) }
        if diff.isBinary, let encoding {
            let attribute = "\(diff.path) working-tree-encoding=\(encoding.workingTreeEncoding)"
            let detail = [
                String(localized: "diff.binary.info", defaultValue: "git treats this file as binary and shows no text comparison.", bundle: .module, comment: "Detail for a UTF-16 text file in the diff"),
                String(localized: "diff.binary.hint", defaultValue: "To compare it as text, add this line to .gitattributes:", bundle: .module, comment: "Followed by a .gitattributes line with working-tree-encoding"),
                attribute,
            ]
            return EmptyStateView.Content(title: String(localized: "diff.binary.textTitle", defaultValue: "\(encoding.name) Text", bundle: .module, comment: "Title for a text file in a wide encoding git treats as binary, e.g. UTF-16 LE Text"), detail: detail, toolTip: attribute)
        }
        if diff.isBinary { return EmptyStateView.Content(title: String(localized: "diff.binary.title", defaultValue: "Binary File", bundle: .module), detail: [String(localized: "diff.binary.detail", defaultValue: "No text comparison possible", bundle: .module)]) }
        let modes = diff.modeChanged ? diff.oldMode.flatMap { old in diff.newMode.map { "\(old) → \($0)" } } : nil
        if let oldPath = diff.oldPath {
            let title = diff.isCopy ? String(localized: "diff.empty.copied", defaultValue: "Copied, content unchanged", bundle: .module) : String(localized: "diff.empty.renamed", defaultValue: "Renamed, content unchanged", bundle: .module)
            let detail = [oldPath, "→ \(diff.path)"] + (modes.map { [String(localized: "diff.fileMode", defaultValue: "File mode \($0)", bundle: .module, comment: "e.g. File mode 100644 → 100755")] } ?? [])
            return EmptyStateView.Content(title: title, detail: detail, detailIsCode: true, toolTip: "\(oldPath) → \(diff.path)")
        }
        if let modes { return EmptyStateView.Content(title: String(localized: "diff.empty.modeOnly", defaultValue: "Only the file mode changed", bundle: .module), detail: [modes], detailIsCode: true) }
        if diff.isNew { return EmptyStateView.Content(title: String(localized: "diff.empty.added", defaultValue: "Empty file added", bundle: .module)) }
        if diff.isDeleted { return EmptyStateView.Content(title: String(localized: "diff.empty.deleted", defaultValue: "Empty file deleted", bundle: .module)) }
        return EmptyStateView.Content(title: String(localized: "diff.empty.noChanges", defaultValue: "No changes", bundle: .module))
    }
}
