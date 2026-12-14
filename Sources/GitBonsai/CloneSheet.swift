import GitBonsaiCore
import AppKit
import GitEngine
import System

/// The "Clone Repository" sheet: edits the source and destination and shows progress and failures for its own attempt.
@MainActor
final class CloneSheet: NSObject, NSTextFieldDelegate {
    private let window: SheetWindow
    private let urlField = NSTextField()
    private let destinationField = NSTextField()
    private let branchField = NSTextField()
    private let submodules = NSButton(checkboxWithTitle: String(localized: "clone.sheet.submodules", defaultValue: "Clone submodules too", bundle: .module), target: nil, action: nil)
    private let shallow = NSButton(checkboxWithTitle: String(localized: "clone.sheet.shallow", defaultValue: "Latest snapshot only (--depth 1)", bundle: .module), target: nil, action: nil)
    private let cloneButton = NSButton(title: String(localized: "clone.sheet.clone", defaultValue: "Clone", bundle: .module, comment: "The clone sheet's confirm button."), target: nil, action: nil)
    private let cancelButton = NSButton(title: String(localized: "common.cancel", defaultValue: "Cancel", bundle: .module), target: nil, action: nil)
    private let chooseButton = NSButton(title: String(localized: "common.chooseEllipsis", defaultValue: "Choose …", bundle: .module), target: nil, action: nil)
    /// Under the destination: why the folder cannot take the clone.
    private let warning = NSTextField(wrappingLabelWithString: "")
    private let progressBar = ProgressBar()
    private let progressLabel = NSTextField(labelWithString: "")
    /// The failure of the last attempt, with git's output behind "Details".
    private let failure = NSStackView()

    private typealias M = Theme.Clone
    private let stack = NSStackView()

    private let settings: AppSettings
    private let pasteboard: Pasteboard
    private let trace: TraceSink
    private var cloneTask: Task<Void, Never>?
    private var attempt = 0
    private var clonedPath: FilePath?
    /// The destination last filled in automatically; once the field differs, the user's choice stays.
    private var suggestedDestination = ""
    private var progressRow: NSView?

    init(settings: AppSettings, pasteboard: Pasteboard, trace: TraceSink) {
        self.settings = settings
        self.pasteboard = pasteboard
        self.trace = trace
        window = SheetWindow(contentRect: NSRect(origin: .zero, size: NSSize(width: M.width, height: M.minimumHeight)), styleMask: [.titled], backing: .buffered, defer: true)
        super.init()
        build()
        cloneButton.target = self
        cloneButton.action = #selector(startClone)
        cancelButton.target = self
        cancelButton.action = #selector(cancel)
        chooseButton.target = self
        chooseButton.action = #selector(chooseDestination)
        window.onCancel = { [weak self] in self?.cancel() }
        window.onReturn = { [weak self] in self?.startClone() }
        if let pasted = pasteboard.string()?.trimmingCharacters(in: .whitespacesAndNewlines), CloneSource.isCloneable(pasted) {
            urlField.stringValue = pasted
        }
        update()
    }

    func run(on parent: NSWindow) async -> FilePath? {
        fitWindow()
        let response = await window.runSheet(on: parent)
        if let cloneTask {
            cloneTask.cancel()
            await cloneTask.value
        }
        return response == .OK ? clonedPath : nil
    }

    private func finishCloning(at path: FilePath) {
        clonedPath = path
        window.endSheet(with: .OK)
    }

    // MARK: - Layout

    private func build() {
        let title = NSTextField(labelWithString: String(localized: "clone.sheet.title", defaultValue: "Clone Repository", bundle: .module))
        title.font = Theme.title
        let info = NSTextField(wrappingLabelWithString: String(localized: "clone.sheet.info", defaultValue: "git clone downloads the repository. Sign-in goes through the credential helper or the SSH agent.", bundle: .module))
        info.font = Theme.caption
        info.textColor = Theme.inkMuted
        urlField.setAccessibilityIdentifier("clone.url")
        destinationField.setAccessibilityIdentifier("clone.destination")
        cloneButton.setAccessibilityIdentifier("clone.submit")
        urlField.placeholderString = String(localized: "clone.sheet.urlPlaceholder", defaultValue: "https://… or git@host:path.git", bundle: .module)
        branchField.placeholderString = String(localized: "clone.sheet.branchPlaceholder", defaultValue: "The remote's default branch", bundle: .module)
        for field in [urlField, destinationField, branchField] {
            field.delegate = self
            field.usesSingleLineMode = true
            field.cell?.wraps = false
            field.cell?.isScrollable = true
        }
        warning.font = Theme.caption
        warning.textColor = Theme.persimmon
        warning.isHidden = true
        let destinationRow = NSStackView(views: [destinationField, chooseButton])
        destinationRow.spacing = Theme.ActionSheet.labelSpacing
        destinationField.setContentHuggingPriority(.defaultLow, for: .horizontal)
        progressBar.heightAnchor.constraint(equalToConstant: M.barHeight).isActive = true
        progressLabel.font = Theme.captionDigits
        progressLabel.textColor = Theme.inkMuted
        let progress = NSStackView(views: [progressBar, progressLabel])
        progress.orientation = .vertical
        progress.alignment = .leading
        progress.spacing = Theme.ActionSheet.labelSpacing
        progress.isHidden = true
        progressRow = progress
        failure.orientation = .vertical
        failure.alignment = .leading
        failure.spacing = Theme.ActionSheet.labelSpacing
        failure.isHidden = true
        cloneButton.keyEquivalent = "\r"
        cloneButton.bezelColor = Theme.moss
        cancelButton.keyEquivalent = "\u{1b}"
        let buttons = NSStackView(views: [NSView(), cancelButton, cloneButton])
        buttons.spacing = Theme.Space.s
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = Theme.ActionSheet.rowSpacing
        stack.edgeInsets = NSEdgeInsets(top: M.padding, left: M.padding, bottom: M.padding, right: M.padding)
        stack.addArrangedSubview(title)
        stack.addArrangedSubview(info)
        stack.setCustomSpacing(M.sectionGap, after: info)
        stack.addArrangedSubview(row(LocalizedStringResource("clone.sheet.url", defaultValue: "URL", bundle: .module), urlField))
        stack.addArrangedSubview(row(LocalizedStringResource("clone.sheet.destination", defaultValue: "Destination", bundle: .module, comment: "Label of the clone sheet's folder field."), destinationRow))
        stack.addArrangedSubview(warning)
        stack.addArrangedSubview(row(LocalizedStringResource("clone.sheet.branch", defaultValue: "Branch", bundle: .module, comment: "Label of the clone sheet's branch field."), branchField))
        stack.addArrangedSubview(submodules)
        stack.addArrangedSubview(shallow)
        stack.setCustomSpacing(M.sectionGap, after: shallow)
        stack.addArrangedSubview(progress)
        stack.addArrangedSubview(failure)
        stack.addArrangedSubview(buttons)
        let fieldWidth = M.width - 2 * M.padding
        for view in [info, warning, progress, progressBar, failure, buttons] as [NSView] {
            view.widthAnchor.constraint(equalToConstant: fieldWidth).isActive = true
        }
        warning.preferredMaxLayoutWidth = fieldWidth
        info.preferredMaxLayoutWidth = fieldWidth
        window.contentView = stack
        window.initialFirstResponder = urlField
    }

    private func row(_ label: LocalizedStringResource, _ control: NSView) -> NSView {
        SheetSupport.captionRow(label, control: control, width: M.width - 2 * M.padding)
    }

    // MARK: - Presentation

    /// While git runs the form is locked; only Cancel stays, and it stops git.
    private func showRunning(_ running: Bool) {
        for control in [urlField, destinationField, branchField, submodules, shallow, chooseButton, cloneButton] as [NSControl] { control.isEnabled = !running }
        progressRow?.isHidden = !running
        if running {
            failure.isHidden = true
            progressBar.fraction = 0
            progressLabel.stringValue = String(localized: "clone.progress.connecting", defaultValue: "Connecting…", bundle: .module)
        }
        fitWindow()
    }

    private func show(_ progress: TransferProgress) {
        progressBar.fraction = progress.fraction
        let completed = progress.completed.formatted(.number.locale(AppLanguage.locale))
        let total = progress.total.formatted(.number.locale(AppLanguage.locale))
        progressLabel.stringValue = String(localized: "clone.progress.phase", defaultValue: "\(Self.title(of: progress.phase)): \(completed) of \(total)", bundle: .module, comment: "Clone progress: the phase, then objects done and all objects.")
    }

    private func showWarning(_ text: String?) {
        warning.stringValue = text ?? ""
        guard warning.isHidden != (text == nil) else { return }
        warning.isHidden = text == nil
        fitWindow()
    }

    private func showFailure(_ error: Error) {
        failure.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let summary = NSTextField(wrappingLabelWithString: "")
        summary.font = Theme.body
        summary.textColor = Theme.persimmon
        summary.preferredMaxLayoutWidth = M.width - 2 * M.padding
        failure.addArrangedSubview(summary)
        if let gitError = error as? GitError {
            summary.setText(gitError.summary)
            if let output = gitError.details {
                let view = FailureDetailsView(details: output, width: M.width - 2 * M.padding, pasteboard: pasteboard)
                view.onToggle = { [weak self] in self?.fitWindow() }
                failure.addArrangedSubview(view)
            }
        } else {
            summary.setText(RefString(verbatim: error.localizedDescription))
        }
        failure.isHidden = false
        fitWindow()
    }

    private func fitWindow() {
        stack.layoutSubtreeIfNeeded()
        let size = NSSize(width: M.width, height: max(stack.fittingSize.height, M.minimumHeight))
        window.setContentSize(size)
    }

    private static func title(of phase: TransferProgress.Phase) -> String {
        switch phase {
        case .counting: String(localized: "clone.progress.counting", defaultValue: "Counting objects", bundle: .module)
        case .compressing: String(localized: "clone.progress.compressing", defaultValue: "Compressing objects", bundle: .module)
        case .receiving: String(localized: "clone.progress.receiving", defaultValue: "Receiving objects", bundle: .module)
        case .resolving: String(localized: "clone.progress.resolving", defaultValue: "Resolving deltas", bundle: .module)
        case .updatingFiles: String(localized: "clone.progress.checkingOut", defaultValue: "Checking out files", bundle: .module)
        }
    }

    // MARK: - Form

    func controlTextDidChange(_ notification: Notification) {
        update()
    }

    private var destinationBase: FilePath {
        settings.repositoryFolders.first ?? FilePath(FileManager.default.homeDirectoryForCurrentUser.path)
    }

    private var sourceURL: String { urlField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var destination: FilePath { FilePath(expandingTilde: destinationField.stringValue.trimmingCharacters(in: .whitespaces)) }

    /// Follows the URL with the destination and checks the folder after every change.
    private func update() {
        let current = destinationField.stringValue
        if current.isEmpty || current == suggestedDestination {
            let name = CloneSource.repositoryName(of: sourceURL) ?? ""
            let suggestion = name.isEmpty ? "" : destinationBase.appending(name).abbreviated
            destinationField.stringValue = suggestion
            suggestedDestination = suggestion
        }
        let problem = destinationProblem
        showWarning(problem)
        cloneButton.isEnabled = !sourceURL.isEmpty && !destination.isEmpty && problem == nil
    }

    /// git clones only into a folder that is missing or empty; saying so before it runs spares a failure.
    private var destinationProblem: String? {
        guard !destination.isEmpty else { return nil }
        switch FolderDestination.at(destination) {
        case .missing, .emptyFolder: return nil
        case .unreadableFolder: return String(localized: "clone.destination.unreadable", defaultValue: "The folder can't be read.", bundle: .module)
        case .file: return String(localized: "clone.destination.fileInTheWay", defaultValue: "A file is in the way at this path.", bundle: .module)
        case .occupiedFolder: return String(localized: "clone.destination.notEmpty", defaultValue: "The folder already exists and isn't empty.", bundle: .module)
        }
    }

    private var options: CloneOptions {
        let branch = branchField.stringValue.trimmingCharacters(in: .whitespaces)
        return CloneOptions(recurseSubmodules: submodules.state == .on, shallow: shallow.state == .on, branch: branch.isEmpty ? nil : branch)
    }

    @objc private func chooseDestination() {
        let current = URL(fileURLWithPath: (destination.isEmpty ? destinationBase : destination).string)
        let title = String(localized: "clone.destination.panelTitle", defaultValue: "Clone Destination", bundle: .module)
        SheetSupport.chooseFolder(title: title, directory: current.deletingLastPathComponent(), name: current.lastPathComponent, on: window) { [weak self] url in
            self?.destinationField.stringValue = (url.path as NSString).abbreviatingWithTildeInPath
            self?.update()
        }
    }

    // MARK: - Clone

    @objc private func startClone() {
        guard cloneTask == nil, cloneButton.isEnabled else { return }
        let url = sourceURL
        let destination = destination
        let options = options
        let clone = CloneUseCase(gitPath: settings.gitExecutable, trace: trace)
        attempt += 1
        let currentAttempt = attempt
        showRunning(true)
        cloneTask = Task { [weak self] in
            do {
                try await clone.run(url: url, to: destination, options: options) { progress in
                    Task { @MainActor in
                        guard let self, self.cloneTask != nil, self.attempt == currentAttempt else { return }
                        self.show(progress)
                    }
                }
                self?.cloneTask = nil
                self?.finishCloning(at: destination)
            } catch is CancellationError {
                self?.cloneTask = nil
                self?.window.endSheet(with: .cancel)
            } catch {
                guard let self else { return }
                cloneTask = nil
                showRunning(false)
                showFailure(error)
                update()
            }
        }
    }

    /// Cancel stops git and waits for its cleanup before dismissing the sheet.
    @objc private func cancel() {
        if let cloneTask {
            trace.note("clone", "cancelling")
            cloneTask.cancel()
            return
        }
        window.endSheet(with: .cancel)
    }

    /// A thin bar that shows the share of the current phase at once, without the system bar's easing.
    private final class ProgressBar: NSView {
        var fraction: Double = 0 { didSet { needsDisplay = true } }

        override func draw(_ dirtyRect: NSRect) {
            let radius = bounds.height / 2
            Theme.hairline.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).fill()
            let filled = CGRect(x: 0, y: 0, width: max(bounds.width * min(max(fraction, 0), 1), bounds.height), height: bounds.height)
            Theme.moss.setFill()
            NSBezierPath(roundedRect: filled, xRadius: radius, yRadius: radius).fill()
        }
    }
}
