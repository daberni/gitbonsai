import GitBonsaiCore
import AppKit
import GitEngine
import TextViewerModel

/// Types into one file of the working tree, shown whole and without its changes in place of the diff, from opening it until editing ends. It keeps what was typed until it is saved, and asks before that would be lost.
@MainActor
final class FileEditor {
    let view = NSView()
    let header = DiffHeaderView()
    let viewer = TextViewer()
    /// The file was saved and the repository read again.
    var onSaved: (() -> Void)?
    /// The user is done with the file or gave the edits up, and the diff takes over again.
    var onDone: (() -> Void)?
    /// The editor left the window, whatever closed it.
    var onClosed: (() -> Void)?
    var onWrapsLinesChange: ((Bool) -> Void)?
    private(set) var selection: FileSelection
    private(set) var hasUnsavedEdits = false
    var wrapsLines = false {
        didSet {
            viewer.wrapsLines = wrapsLines
            showHeader()
        }
    }
    var sideInsets: (leading: CGFloat, trailing: CGFloat) = (0, 0) {
        didSet {
            headerLeading.constant = sideInsets.leading
            headerTrailing.constant = -sideInsets.trailing
            viewer.sideInsets = sideInsets
        }
    }

    private let useCase: EditFileUseCase
    private let prompter: any Prompting
    private var file: EditFileUseCase.File
    private var diff: FileDiff?
    private var saving: Task<Bool, Never>?
    /// What the user goes on to once the question about unsaved edits is answered; a later wish replaces an earlier one.
    private var leaving: (go: () -> Void, stay: () -> Void)?
    private lazy var headerLeading = header.leadingAnchor.constraint(equalTo: view.leadingAnchor)
    private lazy var headerTrailing = header.trailingAnchor.constraint(equalTo: view.trailingAnchor)

    private enum Decision {
        case save, discard
    }

    init(_ file: EditFileUseCase.File, selection: FileSelection, diff: FileDiff?, useCase: EditFileUseCase, prompter: any Prompting) {
        self.file = file
        self.selection = selection
        self.diff = diff
        self.useCase = useCase
        self.prompter = prompter

        viewer.isEditable = true
        viewer.textView.setAccessibilityIdentifier("editor.text")
        viewer.onTextChange = { [weak self] _ in self?.compareWithFile() }
        viewer.onCancel = { [weak self] in self?.done() }
        header.onDone = { [weak self] in self?.done() }
        header.onSave = { [weak self] in self?.save() }
        header.toggles.onChange = { [weak self] toggle, isOn in if toggle == .wrapping { self?.onWrapsLinesChange?(isOn) } }

        view.addConstrainedSubviews([viewer, header])
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: view.topAnchor),
            headerLeading,
            headerTrailing,
            header.heightAnchor.constraint(equalToConstant: Theme.Diff.headerHeight),
            viewer.topAnchor.constraint(equalTo: header.bottomAnchor),
            viewer.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            viewer.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            viewer.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
    }

    // MARK: Editing

    /// Shows the file with the caret in line `line`, `offset` below the top of the view, so the text stays where the diff showed it.
    func start(line: Int, offset: CGFloat) {
        show(file, line: line, offset: offset)
        view.window?.makeFirstResponder(viewer.textView)
    }

    private func show(_ file: EditFileUseCase.File, line: Int, offset: CGFloat) {
        self.file = file
        hasUnsavedEdits = false
        let document = file.content.document
        viewer.show(TextViewer.Content(document: document, language: SyntaxLanguage(path: file.path)))
        let caret = document.range(ofLine: min(max(line, 0), document.lineCount - 1)).location
        viewer.textView.selectionManager.setSelectedRange(NSRange(location: caret, length: 0))
        view.layoutSubtreeIfNeeded()
        viewer.scrollText(to: viewer.linePositions.y(ofLine: document.line(atOffset: caret)) - offset, sideways: 0)
        viewer.refresh()
        showHeader()
    }

    private func compareWithFile() {
        guard let text = viewer.content?.document.text else { return }
        let isEdited = text != file.content.document.text
        guard isEdited != hasUnsavedEdits else { return }
        hasUnsavedEdits = isEdited
        showHeader()
    }

    /// The file's changes were read again; without any left, the header names only the file.
    func follow(_ selection: FileSelection, diff: FileDiff?) {
        self.selection = selection
        self.diff = diff
        showHeader()
    }

    private func showHeader() {
        header.showEditing(selection, diff: diff, hasUnsavedEdits: hasUnsavedEdits, wrapsLines: wrapsLines)
    }

    /// The working tree changed. Without unsaved edits the text follows the file; with some it stays, and saving asks before it overwrites.
    func reload() {
        guard saving == nil, !hasUnsavedEdits else { return }
        Task { [file] in
            // A file that is gone or no longer text keeps its last text; saving tells about it.
            guard let changed = try? await useCase.changed(file), saving == nil, !hasUnsavedEdits, self.file.content.data == file.content.data else { return }
            let line = viewer.selections.first?.start.line ?? viewer.topLine
            show(changed, line: line, offset: viewer.linePositions.y(ofLine: line) - viewer.topOffset)
        }
    }

    // MARK: Saving

    func save() {
        Task { await write() }
    }

    /// Writes the text as it is now; false when it could not be written or the user kept the version on disk.
    private func write() async -> Bool {
        // A second save waits for the first, whose bytes it replaces.
        while let saving { _ = await saving.value }
        guard hasUnsavedEdits, let document = viewer.content?.document else { return true }
        let saving = Task { [file] in await write(document, to: file) }
        self.saving = saving
        let isWritten = await saving.value
        self.saving = nil
        return isWritten
    }

    private func write(_ document: TextDocument, to file: EditFileUseCase.File, overwriting: Bool = false) async -> Bool {
        do {
            self.file = try await useCase.save(document, to: file, overwriting: overwriting) { [weak self] in self?.onSaved?() }
            compareWithFile()
            return true
        } catch WorkingTreeFileError.changedOnDisk {
            guard await confirmsOverwriting(file.path) else { return false }
            return await write(document, to: file, overwriting: true)
        } catch {
            prompter.report(error, title: LocalizedStringResource("failure.file.notSaved", defaultValue: "File not saved", bundle: .module))
            return false
        }
    }

    private func confirmsOverwriting(_ path: String) async -> Bool {
        let title = LocalizedStringResource("files.editor.overwrite.title", defaultValue: "Overwrite the File?", bundle: .module)
        let info = RefString(LocalizedStringResource("files.editor.overwrite.info", defaultValue: "It was changed or deleted on disk after it was opened here. Saving replaces the version on disk.", bundle: .module))
        let confirm = LocalizedStringResource("files.editor.overwrite.confirm", defaultValue: "Overwrite", bundle: .module)
        return await prompter.confirm(.question(title, names: RefString(Pill.path(path)), info: info, confirm: confirm, protectsReturn: true)).isConfirmed
    }

    // MARK: Leaving

    /// Ends editing and shows the diff again.
    private func done() {
        leave { [weak self] in self?.onDone?() }
    }

    /// Runs `go` at once, or with unsaved edits after the user saved or gave them up; `stay` runs when they go on editing.
    func leave(then go: @escaping () -> Void, stay: @escaping () -> Void = {}) {
        guard hasUnsavedEdits else { return go() }
        let isAsking = leaving != nil
        leaving = (go, stay)
        guard !isAsking else { return }
        Task {
            let isSettled = await settle()
            let leaving = leaving
            self.leaving = nil
            if isSettled { leaving?.go() } else { leaving?.stay() }
        }
    }

    /// Asks what becomes of unsaved edits; true once none are left.
    func settle() async -> Bool {
        guard hasUnsavedEdits else { return true }
        let title = LocalizedStringResource("files.editor.unsaved.title", defaultValue: "Save your Changes?", bundle: .module)
        let info = RefString(LocalizedStringResource("files.editor.unsaved.info", defaultValue: "What you typed is lost if you don’t save it.", bundle: .module))
        let save = Confirmation<Decision>.Button(title: String(localized: "common.save", defaultValue: "Save", bundle: .module), choice: .save)
        let discard = Confirmation<Decision>.Button(title: String(localized: "files.editor.unsaved.discard", defaultValue: "Don’t Save", bundle: .module), choice: .discard, isDestructive: true)
        switch await prompter.confirm(Confirmation(title: RefString(title), names: RefString(Pill.path(file.path)), info: info, buttons: [save, discard, .cancel])).choice {
        case .save: return await write() && !hasUnsavedEdits
        case .discard:
            hasUnsavedEdits = false
            onDone?()
            return true
        case nil: return false
        }
    }
}
